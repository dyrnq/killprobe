// 最小 Java 程序:什么都不做,只是睡。
//
// 用来测「JVM 作为容器 PID 1 时,收到 SIGTERM 会怎样」。
//
// JVM 自己装了 SIGTERM handler(见 HotSpot 的 os::signal_handler),
// 所以信号递送得到,JVM 会走有序关闭 → 进程正常退出。
// 但注意:如果注册了 shutdown hook 且 hook 卡住,照样会把关机拖住 ——
// 那是另一种失败模式(模式②),见 SpringBoot 那份。
public class Sleep {
    public static void main(String[] args) throws Exception {
        // 必须在 main 线程里保持存活
        while (true) {
            Thread.sleep(3600_000L);
        }
    }
}
