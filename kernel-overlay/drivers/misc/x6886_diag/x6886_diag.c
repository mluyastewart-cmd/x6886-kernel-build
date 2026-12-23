// SPDX-License-Identifier: GPL-2.0
/*
 * X6886 diagnostics: aggregate memory statistics and passive MT input trace.
 * No process-memory access, synthetic input, or coordinate modification.
 */
#include <linux/fs.h>
#include <linux/input.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/poll.h>
#include <linux/slab.h>
#include <linux/spinlock.h>
#include <linux/sysinfo.h>
#include <linux/uaccess.h>
#include <linux/wait.h>
#include <linux/timekeeping.h>

#define X6886_RING_SIZE 256
#define X6886_IOC_MAGIC 0xB7

struct x6886_ram_stats {
	__u64 totalram_bytes;
	__u64 freeram_bytes;
	__u64 bufferram_bytes;
	__u64 sharedram_bytes;
	__u64 totalswap_bytes;
	__u64 freeswap_bytes;
};

struct x6886_touch_event {
	__u64 timestamp_ns;
	__s32 type;
	__s32 code;
	__s32 value;
};

#define X6886_IOC_GET_RAM _IOR(X6886_IOC_MAGIC, 1, struct x6886_ram_stats)

static struct x6886_touch_event event_ring[X6886_RING_SIZE];
static unsigned int ring_head, ring_tail;
static DEFINE_SPINLOCK(ring_lock);
static DECLARE_WAIT_QUEUE_HEAD(event_wait);

static int x6886_open(struct inode *inode, struct file *file)
{
	return 0;
}

static ssize_t x6886_read(struct file *file, char __user *buf,
			  size_t len, loff_t *ppos)
{
	struct x6886_touch_event ev;
	size_t copied = 0;

	if (len < sizeof(ev))
		return -EINVAL;

	while (len - copied >= sizeof(ev)) {
		unsigned long flags;
		bool available;

		spin_lock_irqsave(&ring_lock, flags);
		available = ring_tail != ring_head;
		if (available) {
			ev = event_ring[ring_tail];
			ring_tail = (ring_tail + 1) % X6886_RING_SIZE;
		}
		spin_unlock_irqrestore(&ring_lock, flags);

		if (!available) {
			if (copied)
				break;
			if (file->f_flags & O_NONBLOCK)
				return -EAGAIN;
			if (wait_event_interruptible(event_wait,
						     READ_ONCE(ring_head) !=
						     READ_ONCE(ring_tail)))
				return -ERESTARTSYS;
			continue;
		}
		if (copy_to_user(buf + copied, &ev, sizeof(ev)))
			return copied ? copied : -EFAULT;
		copied += sizeof(ev);
	}
	return copied;
}

static __poll_t x6886_poll(struct file *file, poll_table *wait)
{
	poll_wait(file, &event_wait, wait);
	return READ_ONCE(ring_head) != READ_ONCE(ring_tail) ?
		EPOLLIN | EPOLLRDNORM : 0;
}

static long x6886_ioctl(struct file *file, unsigned int cmd,
			unsigned long arg)
{
	struct sysinfo si;
	struct x6886_ram_stats stats;

	if (cmd != X6886_IOC_GET_RAM)
		return -ENOTTY;

	si_meminfo(&si);
	si_swapinfo(&si);
	stats.totalram_bytes = (u64)si.totalram * si.mem_unit;
	stats.freeram_bytes = (u64)si.freeram * si.mem_unit;
	stats.bufferram_bytes = (u64)si.bufferram * si.mem_unit;
	stats.sharedram_bytes = (u64)si.sharedram * si.mem_unit;
	stats.totalswap_bytes = (u64)si.totalswap * si.mem_unit;
	stats.freeswap_bytes = (u64)si.freeswap * si.mem_unit;

	return copy_to_user((void __user *)arg, &stats, sizeof(stats)) ?
		-EFAULT : 0;
}

static const struct file_operations x6886_fops = {
	.owner = THIS_MODULE,
	.open = x6886_open,
	.read = x6886_read,
	.poll = x6886_poll,
	.unlocked_ioctl = x6886_ioctl,
	.llseek = no_llseek,
};

static struct miscdevice x6886_misc = {
	.minor = MISC_DYNAMIC_MINOR,
	.name = "x6886_diag",
	.fops = &x6886_fops,
	.mode = 0600,
};

static void x6886_input_event(struct input_handle *handle,
			      unsigned int type, unsigned int code, int value)
{
	struct x6886_touch_event *ev;
	unsigned long flags;

	if (type != EV_ABS && type != EV_KEY)
		return;
	if (type == EV_ABS &&
	    code != ABS_MT_SLOT && code != ABS_MT_TRACKING_ID &&
	    code != ABS_MT_POSITION_X && code != ABS_MT_POSITION_Y &&
	    code != ABS_MT_PRESSURE)
		return;
	if (type == EV_KEY && code != BTN_TOUCH)
		return;

	spin_lock_irqsave(&ring_lock, flags);
	if ((ring_head + 1) % X6886_RING_SIZE == ring_tail)
		ring_tail = (ring_tail + 1) % X6886_RING_SIZE;
	ev = &event_ring[ring_head];
	ev->timestamp_ns = ktime_get_ns();
	ev->type = type;
	ev->code = code;
	ev->value = value;
	ring_head = (ring_head + 1) % X6886_RING_SIZE;
	spin_unlock_irqrestore(&ring_lock, flags);
	wake_up_interruptible(&event_wait);
}

static int x6886_input_connect(struct input_handler *handler,
			       struct input_dev *dev,
			       const struct input_device_id *id)
{
	struct input_handle *handle;
	int error;

	if (!test_bit(EV_ABS, dev->evbit) ||
	    !test_bit(ABS_MT_TRACKING_ID, dev->absbit))
		return -ENODEV;

	handle = kzalloc(sizeof(*handle), GFP_KERNEL);
	if (!handle)
		return -ENOMEM;
	handle->dev = dev;
	handle->handler = handler;
	handle->name = "x6886_diag";
	error = input_register_handle(handle);
	if (error)
		goto err_free;
	error = input_open_device(handle);
	if (error)
		goto err_unregister;
	return 0;

err_unregister:
	input_unregister_handle(handle);
err_free:
	kfree(handle);
	return error;
}

static void x6886_input_disconnect(struct input_handle *handle)
{
	input_close_device(handle);
	input_unregister_handle(handle);
	kfree(handle);
}

static const struct input_device_id x6886_ids[] = {
	{ .flags = INPUT_DEVICE_ID_MATCH_EVBIT,
	  .evbit = { BIT_MASK(EV_ABS) } },
	{ },
};
MODULE_DEVICE_TABLE(input, x6886_ids);

static struct input_handler x6886_handler = {
	.event = x6886_input_event,
	.connect = x6886_input_connect,
	.disconnect = x6886_input_disconnect,
	.name = "x6886_diag",
	.id_table = x6886_ids,
};

static int __init x6886_diag_init(void)
{
	int error;

	error = misc_register(&x6886_misc);
	if (error)
		return error;
	error = input_register_handler(&x6886_handler);
	if (error) {
		misc_deregister(&x6886_misc);
		return error;
	}
	pr_info("x6886_diag: RAM statistics and passive touch tracing enabled\n");
	return 0;
}

static void __exit x6886_diag_exit(void)
{
	input_unregister_handler(&x6886_handler);
	misc_deregister(&x6886_misc);
}

module_init(x6886_diag_init);
module_exit(x6886_diag_exit);
MODULE_DESCRIPTION("X6886 aggregate RAM diagnostics and passive touchscreen event trace");
MODULE_LICENSE("GPL");
