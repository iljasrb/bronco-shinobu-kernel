// SPDX-License-Identifier: GPL-2.0
/*
 * bronco console init: a freestanding PID 1 for the mainline bring-up ramdisk.
 *
 * The mainline Image for the Motorola ThinkPhone (Qualcomm SM8475, "bronco")
 * reaches userspace but has never produced a single byte of console output:
 * the board has no upstream UART console, neither the bronco DTB nor the
 * vendor boot command line selects a console, and the display stack cannot be
 * relied on yet. This init therefore creates a USB CDC-ACM gadget through
 * configfs, pushes the kernel ring buffer to /dev/ttyGS0 (a host sees that as
 * /dev/ttyACM0) and keeps relaying new kernel messages afterwards.
 *
 * While ttyGS0 is unavailable everything is mirrored to /dev/console. That
 * device works either way: with CONFIG_VT_CONSOLE=y the VT console is
 * registered unconditionally from con_init() in drivers/tty/vt/vt.c, so
 * /dev/console is tty0 -> fbcon on the bootloader framebuffer described by the
 * simple-framebuffer node in sm8475-motorola-bronco.dts.
 *
 * Devices appear late (dwc3 probes after userspace starts), so the UDC is
 * polled and the bind is retried. If no gadget can ever be brought up, the log
 * still goes to /dev/console and the board is restarted after ~45 s so that a
 * timing-only signal exists.
 *
 * Freestanding: no libc, no dynamic linker, raw syscalls only. The build flags
 * and the ramdisk packaging live in build-initramfs.sh next to this file.
 */

/* ------------------------------------------------------------------------ */
/* types and constants                                                      */
/* ------------------------------------------------------------------------ */

typedef unsigned long u64;
typedef long s64;

/* include/uapi/asm-generic/unistd.h. aarch64 has no 32-bit compat layer, so
 * these numbers are the same for every arm64 kernel. */
#define NR_mknodat        33
#define NR_mkdirat        34
#define NR_symlinkat      36
#define NR_mount          40
#define NR_openat         56
#define NR_close          57
#define NR_getdents64     61
#define NR_read           63
#define NR_write          64
#define NR_nanosleep      101
#define NR_clock_gettime  113
#define NR_reboot         142

/* include/uapi/asm-generic/fcntl.h */
#define AT_FDCWD          (-100)
#define O_RDONLY          0
#define O_WRONLY          1
#define O_NONBLOCK        04000
#define O_DIRECTORY       040000
#define O_CLOEXEC         02000000

/* include/uapi/linux/mount.h */
#define MS_NOSUID         2
#define MS_NODEV          4
#define MS_NOEXEC         8

/* errno values named below */
#define EPERM             1
#define ENOENT            2
#define EINTR             4
#define EIO               5
#define EAGAIN            11
#define ENOMEM            12
#define EACCES            13
#define EBUSY             16
#define EEXIST            17
#define ENODEV            19
#define EINVAL            22
#define EPIPE             32

/* include/uapi/linux/reboot.h */
#define LINUX_REBOOT_MAGIC1       ((long)0xfee1dead)
#define LINUX_REBOOT_MAGIC2       ((long)672274793)
#define LINUX_REBOOT_CMD_RESTART  ((long)0x01234567)

/* include/uapi/linux/stat.h: character device bit */
#define S_IFCHR           0020000
/* include/linux/kdev_t.h: new_encode_dev(), the format mknodat() expects */
#define DEV_ENC(ma, mi)   ((((ma) & 0xfff) << 8) | ((mi) & 0xff))

/* CLOCK_MONOTONIC from include/uapi/linux/time.h */
#define CLOCK_MONOTONIC   1

/* configfs gadget layout, see Documentation/usb/gadget_configfs.rst */
#define GADGET_DIR        "/sys/kernel/config/usb_gadget/g1"
#define UDC_DIR           "/sys/class/udc"

#define PATH_OSRELEASE    "/proc/sys/kernel/osrelease"
#define PATH_VERSION      "/proc/version"
#define PATH_CMDLINE      "/proc/cmdline"

/* Retained copy of everything ever sent to the USB console. The host may
 * attach its terminal long after the gadget came up, and writes made while the
 * ACM port is closed are dropped by the gadget, so the log is kept here and
 * replayed whenever the host enumerates the gadget. 256 KiB holds the whole
 * default kernel log buffer and lives in .bss, so it does not enlarge the
 * ramdisk archive. */
#define HIST_CAP          (256u * 1024u)

#define UDC_TIMEOUT_MS    20000		/* dwc3 probes late, allow ~20 s */
#define TTY_TIMEOUT_MS    10000
#define CONSOLE_FALLBACK_MS 45000	/* console relay window before restart */
#define POLL_MS           100		/* relay loop period */

#ifndef INIT_TAG
#define INIT_TAG "console-init-1"
#endif

/* ------------------------------------------------------------------------ */
/* raw syscalls                                                             */
/* ------------------------------------------------------------------------ */

/* Single ABI thunk. Unused argument registers are passed as zero; Linux
 * ignores surplus arguments, so every call site can use six slots. */
static long sc(long nr, long a1, long a2, long a3, long a4, long a5, long a6)
{
	register long x8 __asm__("x8") = nr;
	register long x0 __asm__("x0") = a1;
	register long x1 __asm__("x1") = a2;
	register long x2 __asm__("x2") = a3;
	register long x3 __asm__("x3") = a4;
	register long x4 __asm__("x4") = a5;
	register long x5 __asm__("x5") = a6;

	__asm__ __volatile__("svc #0"
			     : "+r"(x0)
			     : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4),
			       "r"(x5)
			     : "memory");
	return x0;
}

static long x_open(const char *path, long flags, long mode)
{
	return sc(NR_openat, AT_FDCWD, (long)path, flags, mode, 0, 0);
}

static long x_close(long fd)
{
	return sc(NR_close, fd, 0, 0, 0, 0, 0);
}

static long x_read(long fd, void *buf, u64 len)
{
	return sc(NR_read, fd, (long)buf, (long)len, 0, 0, 0);
}

static long x_write(long fd, const void *buf, u64 len)
{
	return sc(NR_write, fd, (long)buf, (long)len, 0, 0, 0);
}

static long x_mkdir(const char *path)
{
	return sc(NR_mkdirat, AT_FDCWD, (long)path, 0755, 0, 0, 0);
}

static long x_mknod(const char *path, long mode, long dev)
{
	return sc(NR_mknodat, AT_FDCWD, (long)path, mode, dev, 0, 0);
}

static long x_symlink(const char *target, const char *linkpath)
{
	return sc(NR_symlinkat, (long)target, AT_FDCWD, (long)linkpath, 0, 0, 0);
}

static long x_mount(const char *source, const char *target, const char *fstype,
		    long flags)
{
	return sc(NR_mount, (long)source, (long)target, (long)fstype, flags, 0, 0);
}

struct timespec64 {
	s64 tv_sec;
	s64 tv_nsec;
};

static long x_nanosleep_ms(long ms)
{
	struct timespec64 req;

	if (ms < 0)
		ms = 0;
	req.tv_sec = ms / 1000;
	req.tv_nsec = (ms % 1000) * 1000000L;
	return sc(NR_nanosleep, (long)&req, 0, 0, 0, 0, 0);
}

/* Monotonic milliseconds; -1 when the clock is unavailable. The wait helper
 * below copes with that by counting sleeps instead. */
static long x_mono_ms(void)
{
	struct timespec64 ts;

	if (sc(NR_clock_gettime, CLOCK_MONOTONIC, (long)&ts, 0, 0, 0, 0) < 0)
		return -1;
	return (long)ts.tv_sec * 1000 + (long)(ts.tv_nsec / 1000000L);
}

static long x_reboot_restart(void)
{
	return sc(NR_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
		  LINUX_REBOOT_CMD_RESTART, 0, 0, 0);
}

/* ------------------------------------------------------------------------ */
/* memory and string helpers                                                */
/*                                                                          */
/* These four are defined because the compiler may emit calls to them even in */
/* freestanding mode (struct copies, loop idioms, builtin folding).          */
/* ------------------------------------------------------------------------ */

void *memcpy(void *dst, const void *src, u64 n)
{
	unsigned char *d = dst;
	const unsigned char *s = src;

	while (n--)
		*d++ = *s++;
	return dst;
}

void *memset(void *dst, int c, u64 n)
{
	unsigned char *d = dst;

	while (n--)
		*d++ = (unsigned char)c;
	return dst;
}

void *memmove(void *dst, const void *src, u64 n)
{
	unsigned char *d = dst;
	const unsigned char *s = src;

	if (d < s) {
		while (n--)
			*d++ = *s++;
	} else {
		d += n;
		s += n;
		while (n--)
			*--d = *--s;
	}
	return dst;
}

int memcmp(const void *a, const void *b, u64 n)
{
	const unsigned char *p = a, *q = b;

	while (n--) {
		if (*p != *q)
			return (int)*p - (int)*q;
		p++;
		q++;
	}
	return 0;
}

static u64 slen(const char *s)
{
	u64 n = 0;

	while (s[n])
		n++;
	return n;
}

static int seq(const char *a, const char *b)
{
	while (*a && *a == *b) {
		a++;
		b++;
	}
	return (int)(unsigned char)*a - (int)(unsigned char)*b;
}

/* Join up to three pieces into dst. Every path in this file is a short fixed
 * kernel path; overflow can only truncate, which the caller would then see as
 * a failed syscall that gets reported. */
static void sjoin(char *dst, u64 cap, const char *a, const char *b,
		  const char *c)
{
	u64 n = 0;

	while (a && *a && n + 1 < cap)
		dst[n++] = *a++;
	while (b && *b && n + 1 < cap)
		dst[n++] = *b++;
	while (c && *c && n + 1 < cap)
		dst[n++] = *c++;
	dst[n] = 0;
}

/* Decimal formatting, including negative values. Returns the length. */
static u64 sfmt_long(char *dst, long v)
{
	char tmp[24];
	unsigned long u;
	u64 n = 0, i;

	if (v < 0) {
		dst[n++] = '-';
		u = (unsigned long)(-(v + 1)) + 1;	/* safe for LONG_MIN */
	} else {
		u = (unsigned long)v;
	}
	if (u == 0) {
		tmp[0] = '0';
		i = 1;
	} else {
		for (i = 0; u; i++) {
			tmp[i] = (char)('0' + (u % 10));
			u /= 10;
		}
	}
	while (i--)
		dst[n++] = tmp[i];
	dst[n] = 0;
	return n;
}

static const char *errname(long rc)
{
	switch (-rc) {
	case EPERM:
		return "EPERM";
	case ENOENT:
		return "ENOENT";
	case EIO:
		return "EIO";
	case EAGAIN:
		return "EAGAIN";
	case ENOMEM:
		return "ENOMEM";
	case EACCES:
		return "EACCES";
	case EBUSY:
		return "EBUSY";
	case EEXIST:
		return "EEXIST";
	case ENODEV:
		return "ENODEV";
	case EINVAL:
		return "EINVAL";
	case 28:
		return "ENOSPC";
	case 30:
		return "EROFS";
	case 95:
		return "EOPNOTSUPP";
	default:
		return 0;
	}
}

/* ------------------------------------------------------------------------ */
/* log history and output sinks                                             */
/*                                                                          */
/* All output lands in one byte history first, and two independent cursors   */
/* walk it: one for /dev/ttyGS0, one for /dev/console. That keeps the banner, */
/* the ring buffer dump and the gadget trace in a single ordered stream that  */
/* can be replayed to whichever sink becomes usable later.                   */
/* ------------------------------------------------------------------------ */

static char hist[HIST_CAP];
static u64 hist_len;
static u64 tty_sent;
static u64 con_sent;

static int tty_fd = -1;
static int con_fd = -1;
static int kmsg_fd = -1;

static char gadget_udc[64];		/* UDC name once one was found */

/* Last hard write error seen on the USB console. The relay loop reports it,
 * because a sink cannot log its own failure: that would recurse through
 * push() -> flush_all(). */
static long tty_err;

/* Returns 0 when the sink made progress or is merely full, and a negative
 * errno when it is unusable and should be closed by the caller. */
static long sink_flush(int fd, u64 *sent)
{
	long full_retries = 0;

	while (*sent < hist_len) {
		u64 n = hist_len - *sent;
		long w;

		if (n > 4096)
			n = 4096;
		w = x_write(fd, hist + *sent, n);
		if (w > 0) {
			*sent += (u64)w;
			continue;
		}
		if (w == -EINTR) {
			/* A signal is not expected (PID 1 ignores them until a
			 * handler is installed), but never spin on one. */
			if (full_retries++ < 5)
				continue;
			return 0;
		}
		/* EAGAIN means the sink buffer is full, which is typical for
		 * the ACM port while the host has not read yet. Retry briefly,
		 * then leave the rest queued: the caller runs again soon and
		 * nothing is dropped. */
		if (w == -EAGAIN) {
			if (full_retries < 5) {
				full_retries++;
				x_nanosleep_ms(10);
				continue;
			}
			return 0;
		}
		return w;			/* sink is gone */
	}
	return 0;
}

static void flush_all(void)
{
	if (tty_fd >= 0) {
		long rc = sink_flush(tty_fd, &tty_sent);

		if (rc < 0) {
			/* Unplugged or shut down: drop the descriptor so
			 * tty_try_open() can re-create it, and let the relay
			 * loop report the loss on the remaining path. */
			x_close(tty_fd);
			tty_fd = -1;
			tty_err = rc;
		}
	}
	/* While ttyGS0 is not usable the VT console carries the log. Once USB
	 * works the console is no longer fed: fbcon is slow and the reader we
	 * care about is the host. */
	if (con_fd >= 0 && tty_fd < 0) {
		if (sink_flush(con_fd, &con_sent) < 0) {
			x_close(con_fd);
			con_fd = -1;
		}
	}
}

static void hist_push(const char *buf, u64 n)
{
	u64 drop;

	if (n > HIST_CAP) {		/* keep only the tail of a huge record */
		buf += n - HIST_CAP;
		n = HIST_CAP;
	}
	if (hist_len + n > HIST_CAP) {
		drop = hist_len + n - HIST_CAP;
		memmove(hist, hist + drop, (u64)(hist_len - drop));
		hist_len -= drop;
		tty_sent = (tty_sent > drop) ? tty_sent - drop : 0;
		con_sent = (con_sent > drop) ? con_sent - drop : 0;
	}
	memcpy(hist + hist_len, buf, n);
	hist_len += n;
}

static void push(const char *buf, u64 n)
{
	hist_push(buf, n);
	flush_all();
}

static void out_str(const char *s)
{
	push(s, slen(s));
}

/* One log line assembled from up to four pieces, prefixed with the program
 * name and terminated with a newline. NULL pieces are skipped. */
static void say_parts(const char *a, const char *b, const char *c,
		      const char *d)
{
	char line[512];
	const char *parts[5];
	u64 n = 0;
	int i;

	parts[0] = "console-init: ";
	parts[1] = a;
	parts[2] = b;
	parts[3] = c;
	parts[4] = d;

	for (i = 0; i < 5; i++) {
		const char *p = parts[i];

		if (!p)
			continue;
		while (*p && n + 2 < sizeof(line))
			line[n++] = *p++;
	}
	line[n++] = '\n';
	line[n] = 0;
	out_str(line);
}

static void say(const char *a)
{
	say_parts(a, 0, 0, 0);
}

static void say2(const char *a, const char *b)
{
	say_parts(a, b, 0, 0);
}

/* Append s to a line buffer. Everything here is a short fixed string, so
 * overflow can only truncate. */
static void sadd(char *dst, u64 cap, u64 *len, const char *s)
{
	if (!s)
		return;
	while (*s && *len + 2 < cap)
		dst[(*len)++] = *s++;
	dst[*len] = 0;
}

/* Report the result of one step on a single line. Nothing is skipped
 * silently: success is logged as "[ok]", failure carries the errno number and
 * name. */
static void say_step(const char *what, const char *detail, long rc)
{
	char line[512];
	char num[32];
	const char *name;
	u64 n = 0;

	sadd(line, sizeof(line), &n, "console-init: ");
	sadd(line, sizeof(line), &n, what);
	sadd(line, sizeof(line), &n, detail);
	if (rc >= 0) {
		sadd(line, sizeof(line), &n, " [ok]");
	} else {
		sfmt_long(num, rc);
		name = errname(rc);
		sadd(line, sizeof(line), &n, ": FAILED errno ");
		sadd(line, sizeof(line), &n, num);
		sadd(line, sizeof(line), &n, " (");
		sadd(line, sizeof(line), &n, name ? name : "unknown");
		sadd(line, sizeof(line), &n, ")");
	}
	line[n++] = '\n';
	line[n] = 0;
	out_str(line);
}

/* ------------------------------------------------------------------------ */
/* small file helpers                                                       */
/* ------------------------------------------------------------------------ */

/* Read a text file and cut it at the first newline. */
static long read_line(const char *path, char *buf, u64 cap)
{
	long fd, n;
	u64 i;

	if (cap < 2)
		return -EINVAL;
	fd = x_open(path, O_RDONLY, 0);
	if (fd < 0)
		return fd;
	n = x_read(fd, buf, cap - 1);
	x_close(fd);
	if (n < 0)
		return n;
	buf[n] = 0;
	for (i = 0; i < (u64)n; i++) {
		if (buf[i] == '\n' || buf[i] == '\r') {
			buf[i] = 0;
			break;
		}
	}
	return 0;
}

/* Write a whole attribute file. Kernel attribute stores take the raw value;
 * configfs strips one trailing newline, exactly like echo(1) would. */
static long write_attr(const char *path, const char *value)
{
	long fd, rc, len = (long)slen(value);

	fd = x_open(path, O_WRONLY, 0);
	if (fd < 0)
		return fd;
	rc = x_write(fd, value, (u64)len);
	x_close(fd);
	if (rc < 0)
		return rc;
	if (rc != len)
		return -EIO;
	return 0;
}

static long mkdir_ok(const char *path)
{
	long rc = x_mkdir(path);

	return (rc == -EEXIST) ? 0 : rc;
}

/* Write one gadget attribute, building its path from GADGET_DIR. */
static void gadget_attr(const char *suffix, const char *value, int *ok)
{
	char path[192];
	long rc;

	sjoin(path, sizeof(path), GADGET_DIR, suffix, 0);
	rc = write_attr(path, value);
	if (rc < 0)
		say_step("write to ", path, rc);
	else
		say_parts("wrote ", value, " to ", path);
	*ok &= (rc == 0);
}

/* ------------------------------------------------------------------------ */
/* mounts                                                                   */
/* ------------------------------------------------------------------------ */

static void mount_one(const char *target, const char *fstype, long flags)
{
	long rc;

	/* A failing mkdirat must not stop the mount. With CONFIG_CONFIGFS_FS=y,
	 * configfs_init() registers /sys/kernel/config itself through
	 * sysfs_create_mount_point() (fs/configfs/mount.c), so mkdirat returns
	 * EEXIST there and mkdir_ok() turns that into success. If the node were
	 * missing, sysfs could not provide it either: it is a kernfs tree
	 * without syscall_ops, so kernfs_iop_mkdir() answers EPERM for every
	 * directory in it (fs/kernfs/dir.c). Report whatever happened and let
	 * the mount decide - that is the only order that works for all four
	 * filesystems. */
	rc = mkdir_ok(target);
	if (rc < 0)
		say_step("mkdirat mount point ", target, rc);

	rc = x_mount(fstype, target, fstype, flags);
	if (rc == -EBUSY) {
		/* Already mounted. That is the normal case for /dev:
		 * CONFIG_DEVTMPFS_MOUNT=y makes the kernel mount devtmpfs on
		 * /dev before it starts /init. */
		say_parts("mount ", target, ": already mounted (EBUSY)", 0);
		return;
	}
	say_step("mount ", target, rc);
}

static void mount_all(void)
{
	/* /dev first: the console and the tty both live there. */
	mount_one("/dev", "devtmpfs", 0);
	mount_one("/proc", "proc", MS_NOSUID | MS_NODEV | MS_NOEXEC);
	mount_one("/sys", "sysfs", MS_NOSUID | MS_NODEV | MS_NOEXEC);
	/* configfs has to be mounted below /sys, i.e. after sysfs. */
	mount_one("/sys/kernel/config", "configfs",
		  MS_NOSUID | MS_NODEV | MS_NOEXEC);
}

/* ------------------------------------------------------------------------ */
/* console and kmsg sinks                                                   */
/* ------------------------------------------------------------------------ */

static void mkdev_if_missing(const char *path, long major, long minor)
{
	long rc = x_mknod(path, S_IFCHR | 0600, DEV_ENC(major, minor));

	say_step("mknodat ", path, rc);
}

static void open_console(void)
{
	long fd;

	fd = x_open("/dev/console", O_WRONLY | O_CLOEXEC, 0);
	if (fd < 0) {
		/* devtmpfs may be missing, or /dev may still be the empty
		 * directory from the cpio archive: create the node by hand.
		 * /dev/console is char 5:1. */
		say_step("open /dev/console", "", fd);
		mkdev_if_missing("/dev/console", 5, 1);
		fd = x_open("/dev/console", O_WRONLY | O_CLOEXEC, 0);
	}
	if (fd < 0) {
		say_step("open /dev/console after mknodat", "", fd);
		return;
	}
	con_fd = (int)fd;
	say("opened /dev/console (VT console, visible on the framebuffer)");
}

static void open_kmsg(void)
{
	long fd;

	/* O_NONBLOCK: read() returns EAGAIN once we have caught up with the
	 * ring buffer instead of sleeping until the next printk. */
	fd = x_open("/dev/kmsg", O_RDONLY | O_NONBLOCK | O_CLOEXEC, 0);
	if (fd < 0) {
		say_step("open /dev/kmsg", "", fd);
		mkdev_if_missing("/dev/kmsg", 1, 11);
		fd = x_open("/dev/kmsg", O_RDONLY | O_NONBLOCK | O_CLOEXEC, 0);
	}
	if (fd < 0) {
		say_step("open /dev/kmsg after mknodat", "", fd);
		return;
	}
	kmsg_fd = (int)fd;
}

/* Drain /dev/kmsg into the history. Every read returns one record formatted as
 * "priority,sequence,usec,flags;text"; the prefix is stripped so the stream
 * reads like dmesg output. A fresh descriptor starts at the oldest retained
 * record, which is what makes the first pass a full ring buffer dump. */
/* Emit one /dev/kmsg record, dropping its header so the stream reads like
 * dmesg. The header is what info_print_ext_header() writes:
 *
 *	"%u,%llu,%llu,%c%s;"		level, seq, usec, flags[,caller=..]
 *
 * so it is recognised by three commas and a body of digits, commas, letters
 * and signs before the ';'. A message body cannot look like that by accident,
 * and if it somehow does, dropping it is still the better guess. */
static void kmsg_record(char *line, u64 len)
{
	u64 i, prefix = 0;
	int commas = 0;

	for (i = 0; i < len && i < 52; i++) {
		char c = line[i];

		if (c == ';') {
			if (commas >= 3)
				prefix = i + 1;
			break;
		}
		if (c == ',') {
			commas++;
			continue;
		}
		if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') ||
		      (c >= 'A' && c <= 'Z') || c == '-' || c == '+' || c == '='))
			break;
	}
	if (prefix)
		push(line + prefix, len - prefix);
	else
		push(line, len);
	/* Records normally end with a newline already; add one when they do
	 * not so the host terminal does not stay on the same line. */
	if (!len || line[len - 1] != '\n')
		push("\n", 1);
}

static void kmsg_drain(void)
{
	static char buf[2048];
	long guard;

	if (kmsg_fd < 0)
		return;

	for (guard = 0; guard < 200000; guard++) {
		long n = x_read(kmsg_fd, buf, sizeof(buf) - 1);
		u64 start = 0, i;

		if (n == -EAGAIN)
			return;			/* caught up */
		if (n == -EPIPE) {
			/* The ring buffer lost records before we read them. */
			out_str("console-init: [kmsg overrun, records lost]\n");
			continue;
		}
		if (n <= 0)
			return;

		/* One record per read is what the kernel does, but splitting on
		 * newlines keeps the output correct even if several arrive
		 * together (the harness in /tmp exercised exactly that). */
		for (i = 0; i < (u64)n; i++) {
			if (buf[i] == '\n') {
				kmsg_record(buf + start, i - start + 1);
				start = i + 1;
			}
		}
		if (start < (u64)n)
			kmsg_record(buf + start, (u64)n - start);

		/* Backpressure: when the USB console cannot take more right now
		 * (the host has not opened or read the port yet), stop pulling
		 * records out of the ring buffer for this pass. The history
		 * keeps what was already read, the ring buffer keeps the rest,
		 * and the next pass continues from the same position after the
		 * 100 ms sleep. Without this, a stalled dump would cost a
		 * retry timeout per record. */
		if (tty_fd >= 0 && tty_sent < hist_len)
			return;
	}
}

/* ------------------------------------------------------------------------ */
/* retry windows                                                            */
/*                                                                          */
/* x_mono_ms() can fail in theory, so elapsed time comes from counting loop   */
/* passes there; every pass sleeps POLL_MS.                                  */
/* ------------------------------------------------------------------------ */

struct wait {
	long start;
	long budget;
	long spent;
};

static struct wait wait_new(long budget_ms)
{
	struct wait w;

	w.start = x_mono_ms();
	w.budget = budget_ms;
	w.spent = 0;
	return w;
}

static void wait_tick(struct wait *w)
{
	long now = (w->start >= 0) ? x_mono_ms() : -1;

	if (now >= 0)
		w->spent = now - w->start;
	else
		w->spent += POLL_MS;
}

static int wait_done(struct wait *w)
{
	return w->spent >= w->budget;
}

/* ------------------------------------------------------------------------ */
/* USB gadget through configfs                                              */
/* ------------------------------------------------------------------------ */

struct dirent64 {
	u64 d_ino;
	s64 d_off;
	unsigned short d_reclen;
	unsigned char d_type;
	char d_name[];
};

/* First entry of /sys/class/udc: the name a gadget binds to. On bronco the
 * dwc3 platform device is usb@a600000 and usb_add_gadget() names the UDC after
 * its parent device (drivers/usb/gadget/udc/core.c), so the expected name is
 * "a600000.usb". Never hardcode it: the driver decides. */
static long udc_first(char *out, u64 cap)
{
	static char buf[1024];
	long fd, rc;

	fd = x_open(UDC_DIR, O_RDONLY | O_DIRECTORY, 0);
	if (fd < 0)
		return fd;

	for (;;) {
		long n = sc(NR_getdents64, fd, (long)buf, sizeof(buf), 0, 0, 0);
		long off;

		if (n < 0) {
			rc = n;
			x_close(fd);
			return rc;
		}
		if (n == 0)
			break;
		for (off = 0; off < n;) {
			struct dirent64 *d = (struct dirent64 *)(buf + off);
			u64 i = 0;

			if (d->d_reclen == 0)
				break;
			if (d->d_name[0] && d->d_name[0] != '.') {
				while (d->d_name[i] && i + 1 < cap) {
					out[i] = d->d_name[i];
					i++;
				}
				out[i] = 0;
				x_close(fd);
				return 0;
			}
			off += d->d_reclen;
		}
	}
	x_close(fd);
	return -ENOENT;
}

static long udc_wait(long timeout_ms)
{
	struct wait w = wait_new(timeout_ms);
	long rc;

	for (;;) {
		rc = udc_first(gadget_udc, sizeof(gadget_udc));
		if (rc == 0)
			return 0;
		if (wait_done(&w))
			return rc;
		x_nanosleep_ms(POLL_MS);
		wait_tick(&w);
	}
}

/* Build everything below /sys/kernel/config/usb_gadget/g1 up to the point
 * where a UDC must be assigned. Returns 0 when the tree is complete. */
static long gadget_build(void)
{
	static const struct {
		const char *suffix;
		const char *value;
	} attrs[] = {
		{ "/idVendor",  "0x1d6b" },
		{ "/idProduct", "0x0104" },
		{ "/bcdUSB",    "0x0200" },
		{ "/bcdDevice", "0x0100" },
		{ "/strings/0x409/serialnumber", "bronco-mainline" },
		{ "/strings/0x409/manufacturer", "bronco" },
		{ "/strings/0x409/product",      "bronco mainline console" },
		{ "/configs/c.1/strings/0x409/configuration", "bronco console" },
	};
	char path[192];
	int ok = 1;
	long rc;
	u64 i;

	say("building the configfs gadget");

	rc = mkdir_ok("/sys/kernel/config/usb_gadget");
	if (rc < 0) {
		say_step("mkdirat /sys/kernel/config/usb_gadget", "", rc);
		return rc;
	}

	rc = mkdir_ok(GADGET_DIR);
	say_step("mkdirat ", GADGET_DIR, rc);
	if (rc < 0)
		return rc;

	/* The string and configuration directories must exist before their
	 * attributes can be written. */
	sjoin(path, sizeof(path), GADGET_DIR, "/strings/0x409", 0);
	rc = mkdir_ok(path);
	say_step("mkdirat ", path, rc);
	ok &= (rc == 0);

	sjoin(path, sizeof(path), GADGET_DIR, "/configs/c.1", 0);
	rc = mkdir_ok(path);
	say_step("mkdirat ", path, rc);
	ok &= (rc == 0);

	sjoin(path, sizeof(path), GADGET_DIR, "/configs/c.1/strings/0x409", 0);
	rc = mkdir_ok(path);
	say_step("mkdirat ", path, rc);
	ok &= (rc == 0);

	/* Device, string and configuration descriptors. */
	for (i = 0; i < sizeof(attrs) / sizeof(attrs[0]); i++)
		gadget_attr(attrs[i].suffix, attrs[i].value, &ok);

	/* The ACM function is what turns into /dev/ttyGS0. */
	sjoin(path, sizeof(path), GADGET_DIR, "/functions/acm.gs0", 0);
	rc = mkdir_ok(path);
	say_step("mkdirat ", path, rc);
	ok &= (rc == 0);

	/* Link the function into the configuration. The symlink target is
	 * relative to the directory that holds the link. */
	sjoin(path, sizeof(path), GADGET_DIR, "/configs/c.1/acm.gs0", 0);
	rc = x_symlink("../functions/acm.gs0", path);
	if (rc == -EEXIST)
		rc = 0;
	say_step("symlinkat ../functions/acm.gs0 -> ", path, rc);
	ok &= (rc == 0);

	if (!ok)
		say("one or more gadget attributes failed, trying to bind anyway");

	return 0;
}

/* Wait for a UDC and assign it. This is the step that activates the gadget. */
static long gadget_bind(long timeout_ms)
{
	char path[192];
	char value[96];
	long rc;
	u64 n = 0;

	rc = udc_wait(timeout_ms);
	if (rc < 0) {
		say_step("no UDC in ", UDC_DIR, rc);
		return rc;
	}
	say2("found UDC ", gadget_udc);

	while (gadget_udc[n] && n + 2 < sizeof(value)) {
		value[n] = gadget_udc[n];
		n++;
	}
	value[n++] = '\n';
	value[n] = 0;

	sjoin(path, sizeof(path), GADGET_DIR, "/UDC", 0);
	rc = write_attr(path, value);
	say_step("bind gadget by writing the UDC to ", path, rc);
	return rc;
}

static int tty_try_open(void)
{
	long fd = x_open("/dev/ttyGS0", O_WRONLY | O_NONBLOCK | O_CLOEXEC, 0);

	if (fd < 0)
		return -1;
	tty_fd = (int)fd;
	/* Replay everything: the host was not necessarily reading while the
	 * earlier output was produced, and the ACM port drops writes made
	 * before it is opened. */
	tty_sent = 0;
	if (con_sent < hist_len)
		con_sent = hist_len;
	say("opened /dev/ttyGS0, USB console is live");
	return 0;
}

static long tty_wait(long timeout_ms)
{
	struct wait w = wait_new(timeout_ms);

	for (;;) {
		if (tty_try_open() == 0)
			return 0;
		if (wait_done(&w))
			return -ENOENT;
		x_nanosleep_ms(POLL_MS);
		wait_tick(&w);
	}
}

/* /sys/class/udc/<name>/state reads "not attached", "attached", "powered",
 * "default", "addressed", "configured" or "suspended" (usb_state_string() in
 * drivers/usb/common/common.c). A transition into "configured" means the host
 * enumerated us, so the retained log is worth replaying. */
static int usb_is_configured(void)
{
	char path[192], state[40];

	if (!gadget_udc[0])
		return 0;
	sjoin(path, sizeof(path), UDC_DIR "/", gadget_udc, "/state");
	if (read_line(path, state, sizeof(state)) < 0)
		return 0;
	return seq(state, "configured") == 0;
}

/* ------------------------------------------------------------------------ */
/* banner and relay loop                                                    */
/* ------------------------------------------------------------------------ */

static void banner(void)
{
	char line[512];
	char path[192];

	out_str("\n");
	say("=========================================================");
	say2("bronco mainline USB console init, tag ", INIT_TAG);
	say("the kernel log is relayed from /dev/kmsg to /dev/ttyGS0");

	if (read_line(PATH_OSRELEASE, line, sizeof(line)) == 0)
		say2("kernel release: ", line);
	else
		say("kernel release: <unreadable>");

	if (read_line(PATH_VERSION, line, sizeof(line)) == 0)
		say2("kernel version: ", line);

	if (read_line(PATH_CMDLINE, line, sizeof(line)) == 0)
		say2("kernel cmdline: ", line);

	if (gadget_udc[0]) {
		sjoin(path, sizeof(path), UDC_DIR "/", gadget_udc, "/state");
		if (read_line(path, line, sizeof(line)) == 0 && line[0])
			say2("UDC state: ", line);
		else
			say("UDC state: <unreadable>");
	} else {
		say("UDC state: no gadget bound");
	}

	say("=========================================================");
}

/* Relay kernel messages forever. Never returns: returning from PID 1 makes the
 * kernel panic ("Attempted to kill init"). */
static __attribute__((noreturn)) void relay_forever(void)
{
	/* Start from the state we are in: the history was just replayed when
	 * ttyGS0 was opened, so a second full replay right away would only
	 * duplicate it. Later transitions (re-plug) do trigger one. */
	int was_configured = usb_is_configured();
	long last_check = x_mono_ms();

	for (;;) {
		if (tty_err) {
			/* The USB console broke; say so on whatever is left
			 * (the VT console) and then try to get it back. */
			char num[32];

			sfmt_long(num, tty_err);
			say_parts("write to /dev/ttyGS0 failed, errno ", num,
				  ", reopening it", 0);
			tty_err = 0;
		}

		kmsg_drain();
		flush_all();

		/* ttyGS0 can appear after this loop started, e.g. when the
		 * gadget was bound late. Keep trying. */
		if (tty_fd < 0)
			tty_try_open();

		if (gadget_udc[0]) {
			long now = x_mono_ms();

			if (now - last_check >= 1000 || now < last_check) {
				int configured = usb_is_configured();

				if (configured && !was_configured) {
					tty_sent = 0;
					say("host enumerated the gadget, replaying the retained log");
				}
				was_configured = configured;
				last_check = now;
			}
		}

		x_nanosleep_ms(POLL_MS);
	}
}

/* No usable gadget: keep the log on /dev/console, then restart so that a
 * silent hang and a working init look different from the outside. */
static __attribute__((noreturn)) void console_fallback(void)
{
	struct wait w = wait_new(CONSOLE_FALLBACK_MS);
	struct wait bind_wait = wait_new(1000);
	int announced = 0;

	say("gadget unavailable, relaying to /dev/console");
	for (;;) {
		kmsg_drain();
		flush_all();

		/* dwc3 may still be probing: a late UDC is exactly the case
		 * this window exists for. */
		if (!gadget_udc[0] && wait_done(&bind_wait)) {
			if (gadget_bind(0) == 0) {
				say("a late UDC appeared and the gadget is bound");
				relay_forever();
			}
			bind_wait = wait_new(1000);
		}
		if (!announced && w.spent >= 5000) {
			announced = 1;
			say("still no UDC, the restart will follow in about 40 s");
		}
		if (wait_done(&w))
			break;
		x_nanosleep_ms(POLL_MS);
		wait_tick(&w);
		wait_tick(&bind_wait);
	}

	kmsg_drain();
	flush_all();
	say("rebooting now via reboot(LINUX_REBOOT_CMD_RESTART)");
	say_step("reboot", "", x_reboot_restart());

	/* If the restart was refused we must not exit, so keep relaying
	 * whatever the kernel says next. */
	relay_forever();
}

/* ------------------------------------------------------------------------ */
/* entry point                                                              */
/* ------------------------------------------------------------------------ */

static __attribute__((used, noreturn)) void init_main(void)
{
	long rc;

	out_str("console-init: bronco mainline init started as PID 1\n");

	mount_all();
	open_console();
	open_kmsg();

	/* Bring the USB console up first. Every step along the way is already
	 * in the history, so the host receives the trace as soon as it opens
	 * the port, and the banner below can report the real UDC state. */
	rc = gadget_build();
	if (rc < 0)
		say_step("gadget build", "", rc);

	if (rc == 0) {
		rc = gadget_bind(UDC_TIMEOUT_MS);
		if (rc == 0) {
			rc = tty_wait(TTY_TIMEOUT_MS);
			if (rc < 0)
				say("the gadget is bound but /dev/ttyGS0 never appeared");
		}
	}

	/* Banner first, then the ring buffer, as documented at the top. */
	banner();
	kmsg_drain();
	flush_all();
	say("--- end of the initial kernel ring buffer dump ---");

	if (tty_fd < 0 && !gadget_udc[0])
		console_fallback();

	relay_forever();
}

/* The kernel enters /init with a valid stack and the initramfs argument vector
 * on it; both are ignored. There is no crt0, so _start is plain assembly.
 * init_main never returns, and the branch loop guarantees that even a compiler
 * bug cannot turn into an exit() (which would panic the kernel). */
__asm__(".section .text.start, \"ax\"\n"
	".globl _start\n"
	".type _start, %function\n"
	"_start:\n"
	"\tmov\tx29, xzr\n"
	"\tmov\tx30, xzr\n"
	"\tbl\tinit_main\n"
	"1:\tb\t1b\n"
	".size _start, .-_start\n");
