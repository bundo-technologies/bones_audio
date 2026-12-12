/* Boot sanity probe for the SPU bench toolchain.
 *
 * Reports progress through channels that fail independently, so a single
 * run says WHERE a homebrew binary dies:
 *   0. constructor  -> the crt ran and ctors are alive
 *   1. raw sysTtyWrite on channel 2 and 1 -> the lv2 syscall path works
 *   2. printf + fflush -> newlib stdout is wired to the tty
 *   3. sysFsOpen/Write -> the file system syscalls work
 *   4. exit -> main returned normally
 *
 * If only line 0 appears, main never ran. If 0 and 1 appear but not 2, the
 * toolchain's stdout is broken while syscalls are fine. Nothing here uses a
 * library beyond the syscall inlines, so it isolates the build chain.
 */

#include <stdio.h>
#include <string.h>
#include <sys/tty.h>
#include <lv2/sysfs.h>

static void tty_line(int channel, const char *s)
{
    u32 written = 0;
    sysTtyWrite(channel, s, (u32)strlen(s), &written);
}

__attribute__((constructor)) static void probe_ctor(void)
{
    tty_line(2, "PROBE:0 ctor\n");
    tty_line(1, "PROBE:0 ctor ch1\n");
}

int main(int argc, char **argv)
{
    s32 fd = -1;
    u64 written = 0;
    const char *mark = "PROBE:3 file ok\n";
    char buf[64];

    (void)argc;
    (void)argv;

    /* 1. raw syscall, both channels */
    tty_line(2, "PROBE:1 tty ch2\n");
    tty_line(1, "PROBE:1 tty ch1\n");

    /* 2. newlib stdout */
    printf("PROBE:2 printf\n");
    fflush(stdout);

    /* 3. file system syscalls */
    if (sysFsOpen("/dev_hdd0/tmp/spu_probe.txt",
                  SYS_O_WRONLY | SYS_O_CREAT | SYS_O_TRUNC,
                  &fd, NULL, 0) == 0)
    {
        sysFsWrite(fd, mark, (u64)strlen(mark), &written);
        sysFsClose(fd);
        tty_line(2, "PROBE:3 file ok\n");
    }
    else
    {
        snprintf(buf, sizeof(buf), "PROBE:3 file FAILED fd=%d\n", (int)fd);
        tty_line(2, buf);
    }

    tty_line(2, "PROBE:4 exit\n");
    return 0;
}
