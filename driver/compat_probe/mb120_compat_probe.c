/*
 * Minimal, disposable module-loader probe for MB120 research.
 * One configuration of this probe loaded and unloaded successfully, but
 * that does not establish ABI compatibility for a network driver. Never
 * install it or an experimental driver as a boot-time module.
 */
#include <linux/init.h>
#include <linux/module.h>

static int __init mb120_probe_init(void)
{
	pr_info("mb120_compat_probe: loaded\n");
	return 0;
}

static void __exit mb120_probe_exit(void)
{
	pr_info("mb120_compat_probe: unloaded\n");
}

module_init(mb120_probe_init);
module_exit(mb120_probe_exit);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Disposable MB120 module compatibility probe");
