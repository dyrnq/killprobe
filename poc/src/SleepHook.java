// 带 shutdown hook 的最小 Java 程序 —— 模拟 Spring Boot 的关闭路径。
//
// Spring Boot 的 SpringApplication 会注册一个 shutdown hook,
// 关容器时 JVM 收到 SIGTERM → 跑 hook → hook 结束才退出。
// 如果 hook 里做的是「等数据库连接排空」这类可能卡住的事,
// 整个容器的关闭就会被拖住 —— 这是「模式②:信号递送到了但不退出」。
//
// 这里让 hook 睡 5 分钟,好让 docker stop --timeout 的超时行为可测。
public class SleepHook {
    public static void main(String[] args) throws Exception {
        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            System.err.println("[hook] shutdown hook 开始,睡 300s ...");
            System.err.flush();
            try {
                Thread.sleep(300_000L);
            } catch (InterruptedException ignored) {
            }
            System.err.println("[hook] shutdown hook 结束");
            System.err.flush();
        }));

        System.err.println("[main] 启动完成,等待 SIGTERM");
        System.err.flush();
        while (true) {
            Thread.sleep(3600_000L);
        }
    }
}
