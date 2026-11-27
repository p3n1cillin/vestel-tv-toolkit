/* Reversible ASIX AX88179B CDC-ECM bridge using stable Linux userspace APIs.
 * No kernel module, firmware write, default-route change or autostart.
 * PPP is only an internal packet conduit through the TV's factory kernel.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/ppp_defs.h>
#include <linux/ppp-ioctl.h>
#include <linux/usbdevice_fs.h>
#include <net/if.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define LOCAL_IP "192.168.50.2"
#define PEER_IP "192.168.50.1"
#define FRAME_MAX 2048
#define RX_URBS 8
#define RX_SIZE 16384
#define TX_URBS 16
#define TAG_RX 0x100u
#define TAG_TX 0x200u
#define TAG_NOTIFY 0x300u
#define TX_STALL_SECONDS 2
#define MAX_CONSECUTIVE_ERRORS 50
#define PPP_TXQUEUELEN 500
#define STATS_FILE "/tmp/mb120-usb-ethernet.stats"

static volatile sig_atomic_t stopping;
static int usb=-1, master=-1, slave=-1, unitfd=-1, chanfd=-1;
static int prior_config=-1, claimed0, claimed1, changed_config;
static uint8_t mac[6], peer_mac[6];
static int peer_known;
static uint32_t local_ip, peer_ip;
static const char *local_address=LOCAL_IP, *peer_address=PEER_IP;
static uint64_t rx_frames, tx_frames, rx_ip, tx_ip, arp_replies;
static uint64_t tx_drops, tx_errors, tx_stalls, rx_errors;
static int consecutive_errors, stats_written;
/* Several receive URBs stay queued so the adapter never waits for a resubmit;
 * transmit is asynchronous so a slow USB write cannot stall receive. */
static struct usbdevfs_urb rx_urbs[RX_URBS], tx_urbs[TX_URBS], notify_urb;
static uint8_t rx_buffers[RX_URBS][RX_SIZE], tx_buffers[TX_URBS][FRAME_MAX], notify_buffer[16];
static int rx_pending[RX_URBS], tx_busy[TX_URBS], tx_discarded[TX_URBS], notify_pending;
static time_t tx_since[TX_URBS];
/* Receive/notification completions reaped while transmitting are queued here
 * (FIFO, preserving frame order) and handled only by the event loop. Each
 * URB is queued at most once before it is resubmitted, so this cannot fill. */
static struct usbdevfs_urb *completed[RX_URBS+2];
static unsigned completed_head, completed_count;
static uint16_t fcstab[256];
static int link_state=-1;
static uint32_t link_down_speed, link_up_speed;
static int lan_mode;
static char ppp_iface[IFNAMSIZ];
static void lan_receive(const uint8_t *,size_t);
static void lan_transmit(const uint8_t *,size_t);
static void lan_tick(void);
static void lan_selftest(void);

struct decoder { uint8_t data[FRAME_MAX]; size_t n; int escaped, overflow; };

static void stop_signal(int sig) { (void)sig; stopping=1; }
static void die(const char *what) { perror(what); exit(1); }
static uint16_t be16(const uint8_t *p) { return (uint16_t)((p[0]<<8)|p[1]); }
static uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0]|(p[1]<<8)); }
static uint32_t le32(const uint8_t *p) { return p[0]|((uint32_t)p[1]<<8)|((uint32_t)p[2]<<16)|((uint32_t)p[3]<<24); }
static time_t monotonic_seconds(void) { struct timespec t; if(clock_gettime(CLOCK_MONOTONIC,&t)<0) die("monotonic clock"); return t.tv_sec; }
static void put16(uint8_t *p,uint16_t n) { p[0]=n>>8; p[1]=n; }
/* Bitwise CRC-16/X.25 reference, used to build and selftest the table. */
static uint16_t fcs_byte(uint16_t fcs,uint8_t b) {
    fcs^=b;
    for(int i=0;i<8;i++) fcs=(fcs>>1)^((fcs&1)?0x8408:0);
    return fcs;
}
static void fcs_init(void) { for(int b=0;b<256;b++) fcstab[b]=fcs_byte(0,(uint8_t)b); }
static inline uint16_t fcs_step(uint16_t fcs,uint8_t b) { return (uint16_t)((fcs>>8)^fcstab[(fcs^b)&0xff]); }
static uint16_t fcs_block(uint16_t fcs,const uint8_t *p,size_t n) {
    while(n--) fcs=fcs_step(fcs,*p++);
    return fcs;
}
static uint16_t checksum(const uint8_t *p,size_t n) {
    uint32_t sum=0;
    while(n>=2) { sum+=be16(p); p+=2; n-=2; }
    if(n) sum+=(uint32_t)*p<<8;
    while(sum>>16) sum=(sum&65535)+(sum>>16);
    return (uint16_t)~sum;
}
/* Single pass: FCS is computed while escaping. The channel's receive asyncmap
 * is 0, so the kernel accepts raw control characters; only the flag (0x7e)
 * and escape (0x7d) bytes must be escaped. */
static inline size_t put_escaped(uint8_t *out,size_t k,uint8_t c) {
    if(c==0x7e || c==0x7d) { out[k++]=0x7d; out[k++]=c^0x20; }
    else out[k++]=c;
    return k;
}
static size_t encode_ppp(const uint8_t *ip,size_t n,uint8_t *out,size_t capacity) {
    static const uint8_t header[4]={255,3,0,0x21};
    if(n>FRAME_MAX-6 || capacity<2*(n+6)+2) return 0;
    uint16_t fcs=0xffff; size_t k=0; out[k++]=0x7e;
    for(size_t i=0;i<4;i++) { fcs=fcs_step(fcs,header[i]); k=put_escaped(out,k,header[i]); }
    for(size_t i=0;i<n;i++) { fcs=fcs_step(fcs,ip[i]); k=put_escaped(out,k,ip[i]); }
    fcs^=0xffff;
    k=put_escaped(out,k,(uint8_t)fcs); k=put_escaped(out,k,(uint8_t)(fcs>>8));
    out[k++]=0x7e;
    return k;
}
typedef void (*packet_fn)(const uint8_t *,size_t);
static void decode_ppp(struct decoder *d,const uint8_t *p,size_t n,packet_fn callback) {
    for(size_t i=0;i<n;i++) {
        uint8_t c=p[i];
        if(c==0x7e) {
            if(!d->overflow && !d->escaped && d->n>=4) {
                uint16_t fcs=fcs_block(0xffff,d->data,d->n);
                size_t start=0, end=d->n-2;
                if(end>=2 && d->data[0]==255 && d->data[1]==3) start=2;
                if(start<end && d->data[start]==0) start++;
                if(fcs==0xf0b8 && start<end && d->data[start]==0x21)
                    callback(d->data+start+1,end-start-1);
            }
            d->n=0; d->escaped=0; d->overflow=0;
        } else if(c==0x7d) { d->escaped=1; }
        else {
            if(d->escaped) { c^=0x20; d->escaped=0; }
            if(d->n<sizeof(d->data)) d->data[d->n++]=c;
            else d->overflow=1;
        }
    }
}
static int write_all(int fd,const uint8_t *data,size_t n) {
    while(n && !stopping) {
        ssize_t sent=write(fd,data,n);
        if(sent<0) {
            if(errno==EINTR) continue;
            if(errno==EAGAIN) { struct pollfd p={fd,POLLOUT,0}; poll(&p,1,200); continue; }
            return -1;
        }
        if(!sent) return -1;
        data+=sent; n-=(size_t)sent;
    }
    return n?-1:0;
}
static int control(uint8_t type,uint8_t request,uint16_t value,uint16_t index,
                   void *data,uint16_t n) {
    struct usbdevfs_ctrltransfer c={0};
    c.bRequestType=type; c.bRequest=request; c.wValue=value; c.wIndex=index;
    c.wLength=n; c.timeout=2000; c.data=data;
    return ioctl(usb,USBDEVFS_CONTROL,&c);
}
static void cleanup(void) {
    if(stats_written) { unlink(STATS_FILE); unlink(STATS_FILE ".next"); stats_written=0; }
    if(usb>=0) {
        for(int i=0;i<RX_URBS;i++) if(rx_pending[i]) ioctl(usb,USBDEVFS_DISCARDURB,&rx_urbs[i]);
        for(int i=0;i<TX_URBS;i++) if(tx_busy[i]) ioctl(usb,USBDEVFS_DISCARDURB,&tx_urbs[i]);
        if(notify_pending) ioctl(usb,USBDEVFS_DISCARDURB,&notify_urb);
        /* Drain the discarded URBs so the kernel holds no references to them. */
        struct usbdevfs_urb *done=NULL;
        for(int i=0;i<RX_URBS+TX_URBS+1 && ioctl(usb,USBDEVFS_REAPURBNDELAY,&done)==0;i++) {}
        memset(rx_pending,0,sizeof(rx_pending)); memset(tx_busy,0,sizeof(tx_busy)); notify_pending=0;
        if(claimed1) { struct usbdevfs_setinterface s={1,0}; ioctl(usb,USBDEVFS_SETINTERFACE,&s); }
        unsigned int iface=1;
        if(claimed1) ioctl(usb,USBDEVFS_RELEASEINTERFACE,&iface);
        iface=0;
        if(claimed0) ioctl(usb,USBDEVFS_RELEASEINTERFACE,&iface);
        if(changed_config && prior_config>0) {
            unsigned int cfg=(unsigned)prior_config;
            if(ioctl(usb,USBDEVFS_SETCONFIGURATION,&cfg)<0) perror("restore USB configuration");
        }
        close(usb); usb=-1;
    }
    if(chanfd>=0) close(chanfd);
    if(unitfd>=0) close(unitfd);
    if(slave>=0) close(slave);
    if(master>=0) close(master);
    printf("Stopped: USB rx=%llu tx=%llu, IPv4 rx=%llu tx=%llu, ARP replies=%llu, "
           "TX drops=%llu errors=%llu stalls=%llu, RX errors=%llu\n",
           (unsigned long long)rx_frames,(unsigned long long)tx_frames,
           (unsigned long long)rx_ip,(unsigned long long)tx_ip,(unsigned long long)arp_replies,
           (unsigned long long)tx_drops,(unsigned long long)tx_errors,
           (unsigned long long)tx_stalls,(unsigned long long)rx_errors);
}
static int fatal_usb_status(int status) { return status==-ENODEV || status==-ESHUTDOWN || status==-ENOENT; }
static void submit_rx(int i) {
    struct usbdevfs_urb *u=&rx_urbs[i];
    memset(u,0,sizeof(*u)); u->type=USBDEVFS_URB_TYPE_BULK; u->endpoint=0x82;
    u->buffer=rx_buffers[i]; u->buffer_length=RX_SIZE; u->usercontext=(void *)(uintptr_t)(TAG_RX|(unsigned)i);
    if(ioctl(usb,USBDEVFS_SUBMITURB,u)<0) {
        if(errno==ENODEV || errno==ESHUTDOWN) { fprintf(stderr,"USB disconnected\n"); stopping=1; return; }
        die("submit ECM receive");
    }
    rx_pending[i]=1;
}
static void submit_notify(void) {
    memset(&notify_urb,0,sizeof(notify_urb)); notify_urb.type=USBDEVFS_URB_TYPE_INTERRUPT;
    notify_urb.endpoint=0x81; notify_urb.buffer=notify_buffer; notify_urb.buffer_length=sizeof(notify_buffer);
    notify_urb.usercontext=(void *)(uintptr_t)TAG_NOTIFY;
    if(ioctl(usb,USBDEVFS_SUBMITURB,&notify_urb)<0) {
        if(errno==ENODEV || errno==ESHUTDOWN) { fprintf(stderr,"USB disconnected\n"); stopping=1; return; }
        die("submit ECM notification");
    }
    notify_pending=1;
}
/* Reap every finished URB without blocking. Transmit slots are freed at once;
 * receive/notification URBs are queued for the event loop (never handled here,
 * because this also runs from inside the transmit path). */
static int reap_available(void) {
    int reaped=0; struct usbdevfs_urb *done=NULL;
    while(usb>=0 && ioctl(usb,USBDEVFS_REAPURBNDELAY,&done)==0 && done) {
        unsigned tag=(unsigned)(uintptr_t)done->usercontext, kind=tag&0xff00u, index=tag&0xffu;
        reaped++;
        if(kind==TAG_TX && index<TX_URBS && done==&tx_urbs[index]) {
            int status=done->status;
            tx_busy[index]=0; tx_discarded[index]=0;
            if(status==-ENODEV || status==-ESHUTDOWN) { fprintf(stderr,"USB TX: device gone\n"); stopping=1; }
            else if(status && status!=-ENOENT && status!=-ECONNRESET) tx_errors++;
        } else if((kind==TAG_RX && index<RX_URBS && done==&rx_urbs[index]) ||
                  (kind==TAG_NOTIFY && done==&notify_urb)) {
            if(completed_count<sizeof(completed)/sizeof(completed[0])) {
                completed[(completed_head+completed_count)%(sizeof(completed)/sizeof(completed[0]))]=done;
                completed_count++;
            } else { fprintf(stderr,"Internal completion queue overflow\n"); stopping=1; }
        }
    }
    return reaped;
}
static int note_usb_error(const char *what,int status) {
    if(fatal_usb_status(status)) { fprintf(stderr,"%s status %d; stopping\n",what,status); stopping=1; return 1; }
    rx_errors++;
    if(++consecutive_errors>MAX_CONSECUTIVE_ERRORS) {
        fprintf(stderr,"%s: %d consecutive USB errors (last %d); stopping\n",what,consecutive_errors,status);
        stopping=1; return 1;
    }
    return 0;
}
static int tx_slot_free(void) {
    for(int i=0;i<TX_URBS;i++) if(!tx_busy[i]) return i;
    return -1;
}
/* Returns a transmit buffer, or NULL (frame dropped) if USB stays congested. */
static uint8_t *tx_acquire(int *slot) {
    int i=tx_slot_free();
    if(i<0) { reap_available(); i=tx_slot_free(); }
    if(i<0 && !stopping) {
        struct pollfd p={usb,POLLOUT,0};
        if(poll(&p,1,50)>0) reap_available();
        i=tx_slot_free();
    }
    if(i<0) { tx_drops++; return NULL; }
    *slot=i; return tx_buffers[i];
}
static int tx_submit(int slot,size_t n) {
    uint8_t *frame=tx_buffers[slot];
    if(n<60) { memset(frame+n,0,60-n); n=60; }
    if(n%1024==0) frame[n++]=0; /* Ethernet padding avoids a missing USB short packet. */
    struct usbdevfs_urb *u=&tx_urbs[slot];
    memset(u,0,sizeof(*u)); u->type=USBDEVFS_URB_TYPE_BULK; u->endpoint=0x03;
    u->buffer=frame; u->buffer_length=(int)n; u->usercontext=(void *)(uintptr_t)(TAG_TX|(unsigned)slot);
    if(ioctl(usb,USBDEVFS_SUBMITURB,u)<0) {
        if(errno==ENODEV || errno==ESHUTDOWN) { fprintf(stderr,"USB TX: device gone\n"); stopping=1; }
        else perror("ECM send");
        tx_drops++; return -1;
    }
    tx_busy[slot]=1; tx_discarded[slot]=0; tx_since[slot]=monotonic_seconds();
    tx_frames++; return 0;
}
static void tx_watchdog(time_t now) {
    for(int i=0;i<TX_URBS;i++) if(tx_busy[i] && !tx_discarded[i] && now-tx_since[i]>=TX_STALL_SECONDS) {
        ioctl(usb,USBDEVFS_DISCARDURB,&tx_urbs[i]); /* completes as -ENOENT and is reaped */
        tx_discarded[i]=1; tx_stalls++;
        if(tx_stalls<=3 || tx_stalls%100==0) fprintf(stderr,"USB TX stalled; discarded frame (stalls=%llu)\n",(unsigned long long)tx_stalls);
    }
}
static int usb_send(const uint8_t *data,size_t n) {
    int slot; uint8_t *frame;
    if(n>FRAME_MAX-1 || !(frame=tx_acquire(&slot))) return -1;
    memcpy(frame,data,n);
    return tx_submit(slot,n);
}
static int send_ipv4_to(const uint8_t *dest,const uint8_t *ip,size_t n) {
    int slot; uint8_t *f;
    if(n>1500 || !(f=tx_acquire(&slot))) return -1;
    memcpy(f,dest,6); memcpy(f+6,mac,6); put16(f+12,0x800); memcpy(f+14,ip,n);
    return tx_submit(slot,n+14);
}
static void write_stats(void) {
    FILE *f=fopen(STATS_FILE ".next","w");
    if(!f) return;
    fprintf(f,"link=%d\nspeed_bps=%u\nrx_frames=%llu\ntx_frames=%llu\nrx_ip=%llu\ntx_ip=%llu\n"
              "tx_drops=%llu\ntx_stalls=%llu\nrx_errors=%llu\nmode=%s\n",
            link_state>0,link_down_speed,(unsigned long long)rx_frames,(unsigned long long)tx_frames,
            (unsigned long long)rx_ip,(unsigned long long)tx_ip,(unsigned long long)tx_drops,
            (unsigned long long)tx_stalls,(unsigned long long)rx_errors,lan_mode?"lan":"direct");
    if(fclose(f)==0 && rename(STATS_FILE ".next",STATS_FILE)==0) stats_written=1;
    else unlink(STATS_FILE ".next");
}
static void usb_open_ecm(const char *path) {
    usb=open(path,O_RDWR|O_CLOEXEC);
    if(usb<0) die("open USB device");
    uint8_t d[18];
    if(control(0x80,6,0x100,0,d,sizeof(d))!=18) die("read USB identity");
    if(d[8]!=0x95 || d[9]!=0x0b || d[10]!=0x90 || d[11]!=0x17 || d[12]!=0 || d[13]!=2) {
        fprintf(stderr,"Refusing USB device other than 0b95:1790 revision 0200\n"); exit(1);
    }
    uint8_t cfg=0;
    if(control(0x80,8,0,0,&cfg,1)!=1) die("get current USB config");
    prior_config=cfg;
    uint8_t desc[256];
    int len=control(0x80,6,0x202,0,desc,sizeof(desc));
    if(len<9 || desc[5]!=3) { fprintf(stderr,"Expected CDC-ECM configuration 3\n"); exit(1); }
    int mac_index=-1, data_endpoints=0, ecm_class=0;
    for(int p=0;p+2<=len;) {
        int n=desc[p]; if(n<2 || p+n>len) { fprintf(stderr,"Invalid USB descriptors\n"); exit(1); }
        if(desc[p+1]==4 && n>=9 && desc[p+5]==2 && desc[p+6]==6) ecm_class=1;
        if(desc[p+1]==0x24 && n>=13 && desc[p+2]==0x0f) mac_index=desc[p+3];
        if(desc[p+1]==5 && n>=7 && (desc[p+3]&3)==2 &&
           (desc[p+2]==0x82 || desc[p+2]==3) && le16(desc+p+4)==1024) data_endpoints++;
        p+=n;
    }
    if(!ecm_class || mac_index<0 || data_endpoints!=2) {
        fprintf(stderr,"Unsupported ECM descriptor layout\n"); exit(1);
    }
    len=control(0x80,6,0x300|mac_index,0x409,desc,sizeof(desc));
    if(len<26 || desc[1]!=3) die("read Ethernet MAC string");
    char text[13];
    for(int i=0;i<12;i++) {
        if(desc[3+i*2] || !isxdigit(desc[2+i*2])) { fprintf(stderr,"Invalid MAC string character\n"); exit(1); }
        text[i]=desc[2+i*2];
    }
    text[12]=0;
    for(int i=0;i<6;i++) {
        unsigned int v; if(sscanf(text+2*i,"%2x",&v)!=1) { fprintf(stderr,"Invalid MAC string\n"); exit(1); }
        mac[i]=(uint8_t)v;
    }
    if((mac[0]&1) || !memcmp(mac,"\0\0\0\0\0\0",6)) { fprintf(stderr,"Invalid Ethernet MAC\n"); exit(1); }
    if(cfg!=3) { unsigned int requested=3; if(ioctl(usb,USBDEVFS_SETCONFIGURATION,&requested)<0) die("select ECM config"); changed_config=1; }
    unsigned int iface=0;
    if(ioctl(usb,USBDEVFS_CLAIMINTERFACE,&iface)<0) die("claim ECM control");
    claimed0=1;
    iface=1;
    if(ioctl(usb,USBDEVFS_CLAIMINTERFACE,&iface)<0) die("claim ECM data");
    claimed1=1;
    struct usbdevfs_setinterface alternate={1,1};
    if(ioctl(usb,USBDEVFS_SETINTERFACE,&alternate)<0) die("enable ECM data alternate");
    if(control(0x21,0x43,0x0d,0,NULL,0)<0) die("enable ECM packet filter");
    printf("ECM active: %s MAC=%02x:%02x:%02x:%02x:%02x:%02x (prior config %d)\n",
           path,mac[0],mac[1],mac[2],mac[3],mac[4],mac[5],prior_config);
    for(int i=0;i<RX_URBS && !stopping;i++) submit_rx(i);
    if(!stopping) submit_notify();
}
static void arp_send(int reply,const uint8_t *target) {
    uint8_t f[64]={0};
    if(reply) memcpy(f,target,6); else memset(f,255,6);
    memcpy(f+6,mac,6); put16(f+12,0x806); put16(f+14,1); put16(f+16,0x800);
    f[18]=6; f[19]=4; put16(f+20,reply?2:1); memcpy(f+22,mac,6); memcpy(f+28,&local_ip,4);
    if(reply) memcpy(f+32,target,6);
    memcpy(f+38,&peer_ip,4);
    if(usb_send(f,42)==0 && reply) arp_replies++;
}
static void ethernet_receive(const uint8_t *f,size_t n) {
    if(n<14) return;
    rx_frames++;
    if(lan_mode) { lan_receive(f,n); return; }
    if(be16(f+12)==0x806 && n>=42 && be16(f+14)==1 && be16(f+16)==0x800 && f[18]==6 && f[19]==4) {
        if(memcmp(f+28,&peer_ip,4)==0 && !(f[22]&1)) {
            if(!peer_known) printf("Peer MAC=%02x:%02x:%02x:%02x:%02x:%02x\n",f[22],f[23],f[24],f[25],f[26],f[27]);
            memcpy(peer_mac,f+22,6); peer_known=1;
        }
        if(be16(f+20)==1 && !memcmp(f+38,&local_ip,4) && !memcmp(f+28,&peer_ip,4)) arp_send(1,f+22);
    } else if(be16(f+12)==0x800 && n>=34 && (f[14]>>4)==4 && !memcmp(f+30,&local_ip,4)) {
        size_t length=be16(f+16), header=(f[14]&15)*4;
        if(header<20 || length<header || length>1500 || length>n-14) return;
        if(master>=0) {
            uint8_t framed[2*FRAME_MAX+16]; size_t count=encode_ppp(f+14,length,framed,sizeof(framed));
            if(count && write_all(master,framed,count)==0) rx_ip++;
        }
    }
}
static void ipv4_transmit(const uint8_t *ip,size_t n) {
    if(lan_mode) { lan_transmit(ip,n); return; }
    if(n<20 || n>1500 || (ip[0]>>4)!=4 || be16(ip+2)!=n || !peer_known) return;
    if(memcmp(ip+16,&peer_ip,4)) return; /* isolated direct-link test, not a router */
    if(send_ipv4_to(peer_mac,ip,n)==0) tx_ip++;
}
static void set_address(int sock,const char *name,unsigned long request,const char *ip) {
    struct ifreq r={0}; snprintf(r.ifr_name,sizeof(r.ifr_name),"%s",name);
    struct sockaddr_in *a=(struct sockaddr_in *)&r.ifr_addr;
    a->sin_family=AF_INET;
    if(inet_pton(AF_INET,ip,&a->sin_addr)!=1) { fprintf(stderr,"Invalid IPv4 address\n"); exit(1); }
    if(ioctl(sock,request,&r)<0) die("set PPP interface address");
}
static void ppp_open(void) {
    master=posix_openpt(O_RDWR|O_NOCTTY|O_CLOEXEC);
    if(master<0 || grantpt(master)<0 || unlockpt(master)<0) die("create PPP pseudo-terminal");
    char *name=ptsname(master); if(!name) die("find pseudo-terminal");
    slave=open(name,O_RDWR|O_NOCTTY|O_CLOEXEC); if(slave<0) die("open PPP slave");
    struct termios term; if(tcgetattr(slave,&term)<0) die("read tty mode");
    cfmakeraw(&term); term.c_cflag|=CLOCAL|CREAD; if(tcsetattr(slave,TCSANOW,&term)<0) die("set raw tty");
    int discipline=3; if(ioctl(slave,TIOCSETD,&discipline)<0) die("activate factory PPP line discipline");
    int channel; if(ioctl(slave,PPPIOCGCHAN,&channel)<0) die("get factory PPP channel");
    unitfd=open("/dev/ppp",O_RDWR|O_CLOEXEC); if(unitfd<0) die("open factory PPP device");
    int unit=-1; if(ioctl(unitfd,PPPIOCNEWUNIT,&unit)<0) die("create factory PPP interface");
    chanfd=open("/dev/ppp",O_RDWR|O_CLOEXEC); if(chanfd<0) die("open PPP channel handle");
    if(ioctl(chanfd,PPPIOCATTCHAN,&channel)<0 || ioctl(chanfd,PPPIOCCONNECT,&unit)<0) die("connect factory PPP channel");
    int zero=0; if(ioctl(chanfd,PPPIOCSRASYNCMAP,&zero)<0) die("set PPP receive escape map");
    /* Stop the kernel escaping control characters on transmit; the decoder
     * accepts both forms, so failure only costs throughput. */
    if(ioctl(chanfd,PPPIOCSASYNCMAP,&zero)<0) perror("warning: set PPP transmit escape map");
    struct npioctl mode={PPP_IP,NPMODE_PASS};
    if(ioctl(unitfd,PPPIOCSNPMODE,&mode)<0) die("enable IPv4 on PPP");
    int flags=SC_ENABLE_IP; if(ioctl(unitfd,PPPIOCSFLAGS,&flags)<0) die("set PPP flags");
    char iface[IFNAMSIZ]; snprintf(iface,sizeof(iface),"ppp%d",unit);
    snprintf(ppp_iface,sizeof(ppp_iface),"%s",iface);
    int sock=socket(AF_INET,SOCK_DGRAM,0); if(sock<0) die("open interface control");
    set_address(sock,iface,SIOCSIFADDR,local_address); set_address(sock,iface,SIOCSIFDSTADDR,peer_address);
    set_address(sock,iface,SIOCSIFNETMASK,"255.255.255.255");
    struct ifreq r={0}; snprintf(r.ifr_name,sizeof(r.ifr_name),"%s",iface);
    if(ioctl(sock,SIOCGIFFLAGS,&r)<0) die("read PPP interface flags");
    r.ifr_flags|=IFF_UP; if(ioctl(sock,SIOCSIFFLAGS,&r)<0) die("bring up factory PPP interface");
    /* PPP's default queue of 3 packets drops TCP bursts; allow a real queue. */
    struct ifreq q={0}; snprintf(q.ifr_name,sizeof(q.ifr_name),"%s",iface); q.ifr_qlen=PPP_TXQUEUELEN;
    if(ioctl(sock,SIOCSIFTXQLEN,&q)<0) perror("warning: set PPP txqueuelen");
    close(sock);
    if(fcntl(master,F_SETFL,O_NONBLOCK)<0) die("set PPP nonblocking");
    printf("Factory packet conduit %s: %s -> %s (no default route added)\n",iface,local_address,peer_address);
}
#include "lan.h"
static int probe_reply;
static void probe_receive(const uint8_t *ip,size_t n) {
    if(n>=28 && ip[9]==1 && ip[20]==0 && !memcmp(ip+12,&local_ip,4) && !memcmp(ip+16,&peer_ip,4)) probe_reply=1;
}
static void probe_ppp(void) {
    ppp_open();
    uint8_t ip[28]={0x45,0,0,28,0,1,0,0,64,1,0,0};
    memcpy(ip+12,&peer_ip,4); memcpy(ip+16,&local_ip,4);
    ip[20]=8; ip[24]=0x12; ip[25]=0x34; ip[27]=1;
    put16(ip+22,checksum(ip+20,8)); put16(ip+10,checksum(ip,20));
    uint8_t framed[128]; size_t n=encode_ppp(ip,sizeof(ip),framed,sizeof(framed));
    if(write_all(master,framed,n)<0) die("inject PPP diagnostic echo");
    struct decoder d={0};
    for(int i=0;i<20 && !probe_reply;i++) {
        struct pollfd p={master,POLLIN,0};
        if(poll(&p,1,100)>0) { uint8_t b[4096]; ssize_t got=read(master,b,sizeof(b)); if(got>0) decode_ppp(&d,b,(size_t)got,probe_receive); }
    }
    if(!probe_reply) { fprintf(stderr,"Factory PPP echo probe failed\n"); exit(1); }
    puts("Factory PPP probe passed: IPv4 echo traversed kernel RX and TX.");
}
static uint8_t test_result[FRAME_MAX];
static size_t test_count;
static void test_receive(const uint8_t *p,size_t n) { if(n<=sizeof(test_result)) { memcpy(test_result,p,n); test_count=n; } }
static void selftest(void) {
    const uint8_t bytes[]={0,3,0x7e,0x7d,0x45,1}; uint8_t encoded[128];
    size_t n=encode_ppp(bytes,sizeof(bytes),encoded,sizeof(encoded));
    if(!n || encoded[0]!=0x7e || encoded[n-1]!=0x7e) { fprintf(stderr,"framing selftest failed\n"); exit(1); }
    uint16_t crc=0xffff; int escape=0; size_t count=0;
    for(size_t i=1;i<n-1;i++) { uint8_t b=encoded[i]; if(b==0x7d) { escape=1; continue; } if(escape) { b^=0x20; escape=0; } crc=fcs_byte(crc,b); count++; }
    if(crc!=0xf0b8 || count!=sizeof(bytes)+6 || checksum((uint8_t[]){0,1,0xff,0xfe},4)!=0) { fprintf(stderr,"CRC/checksum selftest failed\n"); exit(1); }
    struct decoder d={0};
    for(size_t i=0;i<n;i++) decode_ppp(&d,encoded+i,1,test_receive);
    if(test_count!=sizeof(bytes) || memcmp(bytes,test_result,test_count)) { fprintf(stderr,"split-frame roundtrip failed\n"); exit(1); }
    test_count=0; encoded[n-2]^=1; decode_ppp(&d,encoded,n,test_receive);
    if(test_count) { fprintf(stderr,"corrupted frame was accepted\n"); exit(1); }
    uint8_t overflow[FRAME_MAX+32]; memset(overflow,0x45,sizeof(overflow)); overflow[0]=overflow[sizeof(overflow)-1]=0x7e;
    decode_ppp(&d,overflow,sizeof(overflow),test_receive);
    if(test_count) { fprintf(stderr,"oversized frame was accepted\n"); exit(1); }
    /* Control characters are no longer escaped: 7e ff 03 00 21 ... */
    n=encode_ppp(bytes,sizeof(bytes),encoded,sizeof(encoded));
    if(encoded[1]!=0xff || encoded[2]!=0x03 || encoded[3]!=0x00 || encoded[4]!=0x21 || encoded[5]!=0x00) {
        fprintf(stderr,"control-character pass-through selftest failed\n"); exit(1);
    }
    /* Table FCS must match the bitwise reference; random frames must roundtrip
     * when delivered in arbitrary chunk sizes. Deterministic LCG for repeatability. */
    static uint8_t random_data[4096], framed[2*FRAME_MAX+16];
    uint32_t seed=0x2545f491u;
    for(size_t i=0;i<sizeof(random_data);i++) { seed=seed*1664525u+1013904223u; random_data[i]=(uint8_t)(seed>>24); }
    for(size_t len=0;len<=sizeof(random_data);len+=(len<64?1:97)) {
        uint16_t reference=0xffff;
        for(size_t i=0;i<len;i++) reference=fcs_byte(reference,random_data[i]);
        if(fcs_block(0xffff,random_data,len)!=reference) { fprintf(stderr,"table FCS mismatch at length %zu\n",len); exit(1); }
    }
    struct decoder rd={0};
    for(int trial=0;trial<500;trial++) {
        seed=seed*1664525u+1013904223u; size_t len=1+(seed>>8)%1500, offset=(seed>>4)%(sizeof(random_data)-1500);
        size_t m=encode_ppp(random_data+offset,len,framed,sizeof(framed));
        if(!m) { fprintf(stderr,"random encode failed\n"); exit(1); }
        test_count=0;
        for(size_t pos=0;pos<m;) {
            seed=seed*1664525u+1013904223u; size_t chunk=1+(seed>>16)%700; if(chunk>m-pos) chunk=m-pos;
            decode_ppp(&rd,framed+pos,chunk,test_receive); pos+=chunk;
        }
        if(test_count!=len || memcmp(test_result,random_data+offset,len)) { fprintf(stderr,"random roundtrip %d failed\n",trial); exit(1); }
    }
    puts("PPP framing, split-frame roundtrip, bad CRC, overflow and IPv4 checksum selftests passed.");
    puts("Table FCS matches bitwise reference; 500 random chunked frames roundtripped.");
    lan_selftest();
}
static void handle_completion(struct usbdevfs_urb *done) {
    unsigned tag=(unsigned)(uintptr_t)done->usercontext;
    if((tag&0xff00u)==TAG_RX) {
        int i=(int)(tag&0xffu);
        rx_pending[i]=0;
        if(done->status) { if(note_usb_error("USB RX",done->status)) return; }
        else {
            consecutive_errors=0;
            if(done->actual_length>0) ethernet_receive(rx_buffers[i],(size_t)done->actual_length);
        }
        if(!stopping) submit_rx(i);
    } else if(done==&notify_urb) {
        notify_pending=0;
        if(done->status) { if(note_usb_error("USB notification",done->status)) return; }
        else if(done->actual_length>=8 && notify_buffer[0]==0xa1 && notify_buffer[1]==0) {
            int link=le16(notify_buffer+2);
            if(link!=link_state) { printf("Ethernet link %s\n",link?"up":"down"); link_state=link; }
        } else if(done->actual_length>=16 && notify_buffer[1]==0x2a) {
            uint32_t down=le32(notify_buffer+8), up=le32(notify_buffer+12);
            if(down!=link_down_speed || up!=link_up_speed) {
                printf("CDC Ethernet speed: down=%u up=%u bps\n",down,up);
                link_down_speed=down; link_up_speed=up;
            }
        }
        if(!stopping) submit_notify();
    }
}
static void process_completed(void) {
    /* Bounded so a flood cannot starve the transmit side; the rest is handled
     * on the next loop iteration (poll then uses a zero timeout). */
    for(int budget=64;budget>0 && completed_count && !stopping;budget--) {
        struct usbdevfs_urb *done=completed[completed_head];
        completed_head=(completed_head+1)%(sizeof(completed)/sizeof(completed[0]));
        completed_count--;
        handle_completion(done);
    }
}
static void event_loop(int seconds,int bridge) {
    static uint8_t b[16384];
    struct decoder d={0}; time_t end=monotonic_seconds()+seconds, last_arp=0, last_stats=0;
    while(!stopping && (!seconds || monotonic_seconds()<end)) {
        time_t now=monotonic_seconds();
        if(lan_mode) lan_tick();
        else if(now-last_arp>=2 && !peer_known) { arp_send(0,NULL); last_arp=now; }
        if(bridge && now-last_stats>=5) { write_stats(); last_stats=now; }
        tx_watchdog(now);
        struct pollfd fds[2]={{usb,POLLOUT,0},{master,POLLIN,0}};
        int result=poll(fds,bridge?2:1,completed_count?0:200);
        if(result<0) { if(errno==EINTR) continue; die("poll bridge"); }
        if(fds[0].revents&(POLLERR|POLLHUP|POLLNVAL)) { fprintf(stderr,"USB disconnected or failed\n"); break; }
        if(fds[0].revents&POLLOUT) reap_available();
        process_completed();
        if(bridge && master>=0 && (fds[1].revents&POLLIN)) {
            /* Drain what the kernel has queued (bounded) to batch transmits. */
            for(int reads=0;reads<16 && !stopping;reads++) {
                ssize_t n=read(master,b,sizeof(b));
                if(n>0) decode_ppp(&d,b,(size_t)n,ipv4_transmit);
                else { if(n<0 && errno==EINTR) continue; break; }
                if((size_t)n<sizeof(b)) break;
            }
        }
    }
}
int main(int argc,char **argv) {
    setvbuf(stdout,NULL,_IOLBF,0); signal(SIGINT,stop_signal); signal(SIGTERM,stop_signal); signal(SIGPIPE,SIG_IGN);
    fcs_init();
    inet_pton(AF_INET,LOCAL_IP,&local_ip); inet_pton(AF_INET,PEER_IP,&peer_ip);
    if(argc==2 && !strcmp(argv[1],"--selftest")) { selftest(); return 0; }
    if(argc==2 && !strcmp(argv[1],"--probe-ppp")) { atexit(cleanup); probe_ppp(); return 0; }
    if(argc==3 && !strcmp(argv[1],"--lan")) {
        lan_mode=1; atexit(cleanup); atexit(lan_remove_state);
        lan_remove_state(); usb_open_ecm(argv[2]); event_loop(0,1); return 0;
    }
    if(argc<3 || (strcmp(argv[1],"--usb-test") && strcmp(argv[1],"--bridge"))) {
        fprintf(stderr,"Usage: %s --selftest | --probe-ppp | --lan DEVICE | --usb-test DEVICE [SECONDS] | --bridge DEVICE [SECONDS [LOCAL_IP PEER_IP]]\n",argv[0]); return 2;
    }
    int bridge=!strcmp(argv[1],"--bridge");
    char *tail=NULL; long duration=argc>3?strtol(argv[3],&tail,10):30;
    if((tail && (!argv[3][0] || *tail)) || duration<0 || (!duration && !bridge) || duration>3600 || (argc!=3 && argc!=4 && argc!=6)) {
        fprintf(stderr,"Duration must be 1..3600 seconds (0 means until stopped in bridge mode); both optional IPs are required\n"); return 2;
    }
    int seconds=(int)duration;
    if(argc==6) {
        local_address=argv[4]; peer_address=argv[5];
        if(inet_pton(AF_INET,local_address,&local_ip)!=1 || inet_pton(AF_INET,peer_address,&peer_ip)!=1 || local_ip==peer_ip) {
            fprintf(stderr,"Invalid or identical IPv4 addresses\n"); return 2;
        }
    }
    atexit(cleanup);
    if(bridge) ppp_open();
    usb_open_ecm(argv[2]); event_loop(seconds,bridge); return 0;
}
