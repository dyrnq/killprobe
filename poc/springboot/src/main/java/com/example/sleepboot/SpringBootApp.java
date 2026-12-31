package com.example.sleepboot;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.context.ConfigurableApplicationContext;

/**
 * 最小 Spring Boot 应用:只保持进程活着,不监听端口。
 *
 * 用来观察 Spring Boot 的关闭路径:
 *   SpringApplication 在启动时注册了一个 shutdown hook
 *   (AbstractApplicationContext#registerShutdownHook),
 *   所以 JVM 收到 SIGTERM 时会走 Spring 的优雅关闭流程。
 *
 * 默认 Spring Boot 的关闭很快(关 context、跑 DisposableBean、关连接池),
 * 所以这里预期是「优雅退出」;而 SleepHook 那份演示的是
 * 「hook 卡住 → 拖住关机」的极端情况(模式②)。
 */
@SpringBootApplication
public class SpringBootApp {
    public static void main(String[] args) {
        ConfigurableApplicationContext ctx = SpringApplication.run(SpringBootApp.class, args);
        System.err.println("[spring] started, waiting for SIGTERM");
        System.err.flush();
        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            System.err.println("[spring] shutdown hook invoked");
            System.err.flush();
            ctx.close();
        }));
        try {
            Thread.currentThread().join();
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
