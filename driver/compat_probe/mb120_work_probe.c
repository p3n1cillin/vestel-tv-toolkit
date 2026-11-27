/* Disposable test of the TV's delayed-work module ABI. Never autoload. */
#include <linux/init.h>
#include <linux/module.h>
#include <linux/workqueue.h>
#include <linux/jiffies.h>

static void mb120_work_probe_run(struct work_struct *work)
{
	pr_info("mb120_work_probe: delayed work ran\n");
}

static DECLARE_DELAYED_WORK(mb120_probe_work, mb120_work_probe_run);

static int __init mb120_work_probe_init(void)
{
	pr_info("mb120_work_probe: scheduling delayed work\n");
	return schedule_delayed_work(&mb120_probe_work, msecs_to_jiffies(1000)) ? 0 : -EINVAL;
}

static void __exit mb120_work_probe_exit(void)
{
	cancel_delayed_work_sync(&mb120_probe_work);
	pr_info("mb120_work_probe: unloaded\n");
}

module_init(mb120_work_probe_init);
module_exit(mb120_work_probe_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Disposable MB120 delayed-work ABI probe");
