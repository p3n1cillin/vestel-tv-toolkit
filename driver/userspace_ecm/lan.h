/* Router mode: DHCPv4 over USB Ethernet, bounded ARP cache and lease lifetime.
 * Included into mb120_ecm.c; direct-link mode remains unchanged. RFC 2131/5227.
 * No default route is modified here. An explicit supervisor promotes a tested
 * gateway, preserving Wi-Fi for rollback. IPv6/VLANs are not supported. */
#define LAN_STATE "/tmp/mb120-usb-lan.lease"
struct lease { uint32_t address, mask, router, server, dns, seconds; int type; };
struct neighbor { uint32_t ip; uint8_t mac[6]; time_t seen; };
struct waiting { uint32_t hop; uint8_t ip[1500]; size_t n; time_t since; };
static struct lease lan_lease, offered;
static struct neighbor neighbors[32];
static struct waiting waiting[16];
static uint32_t xid;
static int dhcp_state; /* 0 discover, 1 request, 2 conflict probe, 3 bound */
static time_t dhcp_sent, bound_at, probe_at;
static int probes;
static char lan_address[INET_ADDRSTRLEN], lan_router[INET_ADDRSTRLEN];
static void lan_remove_state(void) { unlink(LAN_STATE); unlink(LAN_STATE ".next"); }
static uint32_t get_ip(const uint8_t *p) { uint32_t v; memcpy(&v,p,4); return v; }
static int unicast_ip(uint32_t ip) {
    uint32_t h=ntohl(ip);
    return h && h!=0xffffffff && (h>>24)!=127 && (h>>24)<224 && (h>>24)!=0 && (h>>16)!=0xa9fe;
}
static int valid_lease(const struct lease *l) {
    uint32_t m=ntohl(l->mask), inv=~m, host=ntohl(l->address)&inv;
    return l->type==5 && unicast_ip(l->address) && unicast_ip(l->router) &&
        unicast_ip(l->server) && m && !(inv&(inv+1)) && inv>=3 && host && host!=inv &&
        (l->address&l->mask)==(l->router&l->mask) && l->address!=l->router && l->seconds>=60;
}
static int parse_dhcp(const uint8_t *p,size_t n,struct lease *l) {
    if(n<240 || p[0]!=2 || p[1]!=1 || p[2]!=6 || get_ip(p+4)!=xid ||
       memcmp(p+28,mac,6) || memcmp(p+236,"\x63\x82\x53\x63",4)) return 0;
    memset(l,0,sizeof(*l)); l->address=get_ip(p+16);
    int ended=0;
    for(size_t i=240;i<n;) {
        unsigned opt=p[i++]; if(!opt) continue; if(opt==255) { ended=1; break; }
        if(i>=n) return 0;
        size_t k=p[i++]; if(k>n-i) return 0;
        if(opt==53 && k==1) l->type=p[i];
        else if(opt==1 && k==4) l->mask=get_ip(p+i);
        else if(opt==3 && k>=4 && k%4==0) l->router=get_ip(p+i);
        else if(opt==6 && k>=4 && k%4==0) l->dns=get_ip(p+i);
        else if(opt==54 && k==4) l->server=get_ip(p+i);
        else if(opt==51 && k==4) l->seconds=ntohl(get_ip(p+i));
        i+=k;
    }
    return ended && (l->type==2 || l->type==5 || l->type==6);
}
static void dhcp_send(int type) {
    uint8_t frame[600]={0}; memset(frame,255,6); memcpy(frame+6,mac,6); put16(frame+12,0x800);
    uint8_t *ip=frame+14, *udp=ip+20, *p=udp+8;
    p[0]=1; p[1]=1; p[2]=6; memcpy(p+4,&xid,4); put16(p+10,0x8000);
    if(dhcp_state==3) memcpy(p+12,&local_ip,4);
    memcpy(p+28,mac,6); memcpy(p+236,"\x63\x82\x53\x63",4);
    size_t n=240; p[n++]=53; p[n++]=1; p[n++]=(uint8_t)type;
    p[n++]=61; p[n++]=7; p[n++]=1; memcpy(p+n,mac,6); n+=6;
    if(dhcp_state==1) {
        p[n++]=50; p[n++]=4; memcpy(p+n,&offered.address,4); n+=4;
        p[n++]=54; p[n++]=4; memcpy(p+n,&offered.server,4); n+=4;
    }
    p[n++]=55; p[n++]=4; p[n++]=1; p[n++]=3; p[n++]=6; p[n++]=51; p[n++]=255;
    if(n<300) n=300;
    ip[0]=0x45; put16(ip+2,(uint16_t)(28+n)); ip[8]=64; ip[9]=17;
    if(dhcp_state==3) memcpy(ip+12,&local_ip,4);
    memset(ip+16,255,4); put16(ip+10,checksum(ip,20));
    put16(udp,68); put16(udp+2,67); put16(udp+4,(uint16_t)(8+n));
    usb_send(frame,14+28+n); dhcp_sent=monotonic_seconds();
}
static void lan_arp(uint32_t sender,uint32_t target,const uint8_t *target_mac,int reply) {
    uint8_t f[64]={0}; if(reply) memcpy(f,target_mac,6); else memset(f,255,6);
    memcpy(f+6,mac,6); put16(f+12,0x806); put16(f+14,1); put16(f+16,0x800);
    f[18]=6; f[19]=4; put16(f+20,reply?2:1); memcpy(f+22,mac,6); memcpy(f+28,&sender,4);
    if(reply) memcpy(f+32,target_mac,6);
    memcpy(f+38,&target,4); if(usb_send(f,42)==0 && reply) arp_replies++;
}
static void send_ip_mac(const uint8_t *ip,size_t n,const uint8_t *dest) {
    if(send_ipv4_to(dest,ip,n)==0) tx_ip++;
}
static void learn_neighbor(uint32_t addr,const uint8_t *hw) {
    if(!unicast_ip(addr) || (hw[0]&1) || !memcmp(hw,"\0\0\0\0\0\0",6) ||
       !memcmp(hw,mac,6) || (addr&lan_lease.mask)!=(local_ip&lan_lease.mask)) return;
    size_t slot=0;
    for(size_t i=0;i<32;i++) {
        if(neighbors[i].ip==addr) { slot=i; break; }
        if(neighbors[i].seen<neighbors[slot].seen) slot=i;
    }
    neighbors[slot].ip=addr; memcpy(neighbors[slot].mac,hw,6); neighbors[slot].seen=monotonic_seconds();
    for(size_t i=0;i<16;i++) if(waiting[i].n && waiting[i].hop==addr) {
        send_ip_mac(waiting[i].ip,waiting[i].n,hw); waiting[i].n=0;
    }
}
static void lan_transmit(const uint8_t *ip,size_t n) {
    if(dhcp_state!=3 || n<20 || n>1500 || (ip[0]>>4)!=4 || be16(ip+2)!=n) return;
    uint32_t dest=get_ip(ip+16);
    if(!unicast_ip(dest)) return;
    uint32_t hop=(dest&lan_lease.mask)==(local_ip&lan_lease.mask)?dest:peer_ip;
    for(size_t i=0;i<32;i++) if(neighbors[i].ip==hop && monotonic_seconds()-neighbors[i].seen<120) {
        send_ip_mac(ip,n,neighbors[i].mac); return;
    }
    for(size_t i=0;i<16;i++) if(!waiting[i].n) {
        waiting[i].hop=hop; waiting[i].n=n; memcpy(waiting[i].ip,ip,n); waiting[i].since=monotonic_seconds(); break;
    }
    lan_arp(local_ip,hop,NULL,0);
}
static void lan_receive(const uint8_t *f,size_t n) {
    if(be16(f+12)==0x806 && n>=42 && be16(f+14)==1 && be16(f+16)==0x800 && f[18]==6 && f[19]==4 &&
       !memcmp(f+6,f+22,6) && !(f[22]&1) && (be16(f+20)==1 || be16(f+20)==2)) {
        uint32_t sender=get_ip(f+28), target=get_ip(f+38);
        if(dhcp_state==2 && memcmp(f+22,mac,6) &&
           (sender==lan_lease.address || (!sender && target==lan_lease.address))) {
            fprintf(stderr,"DHCP address conflict; refusing the lease\n"); stopping=1; return;
        }
        if(dhcp_state==3) {
            if(sender==local_ip && memcmp(f+22,mac,6)) {
                fprintf(stderr,"Active LAN address conflict; withdrawing lease\n"); lan_remove_state(); stopping=1; return;
            }
            learn_neighbor(sender,f+22);
            if(be16(f+20)==1 && target==local_ip && unicast_ip(sender)) lan_arp(local_ip,sender,f+22,1);
        }
        return;
    }
    if(be16(f+12)!=0x800 || n<34 || (f[14]>>4)!=4) return;
    const uint8_t *ip=f+14; size_t h=(ip[0]&15)*4, length=be16(ip+2);
    if(h<20 || length<h || length>1500 || length>n-14 || checksum(ip,h)) return;
    if(ip[9]==17 && length>=h+8 && be16(ip+h)==67 && be16(ip+h+2)==68) {
        size_t u=be16(ip+h+4); struct lease l;
        if((be16(ip+6)&0x3fff) || u<8 || u>length-h) return;
        if(be16(ip+h+6)) {
            uint8_t checked[1512]={0}; memcpy(checked,ip+12,8); checked[9]=17; put16(checked+10,(uint16_t)u);
            memcpy(checked+12,ip+h,u); if(checksum(checked,u+12)) return;
        }
        if(!parse_dhcp(ip+h+8,u-8,&l)) return;
        if(dhcp_state==0 && l.type==2 && unicast_ip(l.address) && unicast_ip(l.server)) {
            offered=l; dhcp_state=1; dhcp_send(3);
        } else if((dhcp_state==1 || dhcp_state==3) && l.server==offered.server) {
            if(l.type==6) { fprintf(stderr,"DHCP lease rejected\n"); stopping=1; }
            else if(valid_lease(&l) && l.address==offered.address) {
                if(dhcp_state==3 && (l.address!=lan_lease.address || l.mask!=lan_lease.mask || l.router!=lan_lease.router)) {
                    fprintf(stderr,"DHCP network changed; restart needed\n"); stopping=1; return;
                }
                lan_lease=l; bound_at=monotonic_seconds();
                if(dhcp_state!=3) { dhcp_state=2; probe_at=0; probes=0; }
                else puts("DHCP lease renewed");
            }
        }
        return;
    }
    if(dhcp_state==3 && get_ip(ip+16)==local_ip && !memcmp(f,mac,6) && master>=0) {
        uint8_t framed[2*FRAME_MAX+16]; size_t count=encode_ppp(ip,length,framed,sizeof(framed));
        if(count && write_all(master,framed,count)==0) rx_ip++;
    }
}
static void publish_lease(void) {
    char mask_text[INET_ADDRSTRLEN], dns_text[INET_ADDRSTRLEN];
    inet_ntop(AF_INET,&lan_lease.mask,mask_text,sizeof(mask_text));
    inet_ntop(AF_INET,&lan_lease.dns,dns_text,sizeof(dns_text));
    FILE *f=fopen(LAN_STATE ".next","w"); if(!f) die("write LAN lease state");
    fprintf(f,"%s\n%s\n%s\n%s\n%s\n",ppp_iface,lan_address,lan_router,mask_text,dns_text);
    if(fclose(f) || rename(LAN_STATE ".next",LAN_STATE)) die("publish LAN lease state");
}
static void lan_tick(void) {
    time_t now=monotonic_seconds();
    if(!xid) {
        int random_fd=open("/dev/urandom",O_RDONLY|O_CLOEXEC);
        if(random_fd<0 || read(random_fd,&xid,sizeof(xid))!=(ssize_t)sizeof(xid)) die("DHCP transaction randomness");
        close(random_fd); if(!xid) xid=1;
    }
    if(link_state==0) return;
    if(dhcp_state<=1 && now-dhcp_sent>=4) dhcp_send(dhcp_state==0?1:3);
    if(dhcp_state==2 && now-probe_at>=1) {
        probe_at=now;
        if(probes++<3) lan_arp(0,lan_lease.address,NULL,0);
        else {
            local_ip=lan_lease.address; peer_ip=lan_lease.router;
            inet_ntop(AF_INET,&local_ip,lan_address,sizeof(lan_address)); inet_ntop(AF_INET,&peer_ip,lan_router,sizeof(lan_router));
            local_address=lan_address; peer_address=lan_router;
            ppp_open(); dhcp_state=3; publish_lease(); lan_arp(local_ip,peer_ip,NULL,0);
            printf("Router DHCP lease: TV=%s gateway=%s lifetime=%u seconds\n",lan_address,lan_router,lan_lease.seconds);
        }
    }
    if(dhcp_state==3) {
        uint64_t age=(uint64_t)(now-bound_at);
        if(age>=lan_lease.seconds) { fprintf(stderr,"DHCP lease expired\n"); stopping=1; lan_remove_state(); }
        else if(age>=lan_lease.seconds/2 && now-dhcp_sent>=10) dhcp_send(3);
        for(size_t i=0;i<16;i++) if(waiting[i].n && now-waiting[i].since>=2) waiting[i].n=0;
    }
}
static void lan_selftest(void) {
    uint8_t p[300]={2,1,6}; struct lease l; xid=0x12345678; memcpy(p+4,&xid,4); memcpy(p+28,mac,6);
    memcpy(p+236,"\x63\x82\x53\x63",4); p[240]=53; p[241]=1; p[242]=2; p[243]=255;
    if(!parse_dhcp(p,sizeof(p),&l) || l.type!=2) die("DHCP offer selftest");
    p[4]^=1; if(parse_dhcp(p,sizeof(p),&l)) die("DHCP foreign transaction accepted"); p[4]^=1;
    p[243]=1; p[244]=255; if(parse_dhcp(p,sizeof(p),&l)) die("DHCP truncated option accepted");
    l=(struct lease){0}; l.type=5; l.address=inet_addr("192.168.0.121"); l.router=inet_addr("192.168.0.1");
    l.server=l.router; l.mask=inet_addr("255.255.255.0"); l.seconds=3600;
    if(!valid_lease(&l)) die("DHCP valid lease rejected");
    l.router=inet_addr("192.168.1.1"); if(valid_lease(&l)) die("DHCP off-link router accepted");
    l.router=inet_addr("192.168.0.1"); l.mask=inet_addr("255.0.255.0"); if(valid_lease(&l)) die("DHCP invalid mask accepted");
    xid=0; puts("DHCP transaction, option bounds, router/subnet lease validation selftests passed.");
}
