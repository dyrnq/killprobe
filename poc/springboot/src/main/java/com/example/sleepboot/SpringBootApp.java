package com.example.sleepboot;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.context.ApplicationListener;
import org.springframework.context.event.ContextClosedEvent;

/**
 * 最小 Spring Boot 应用:只保持进程活着,不监听端口。
 *
 * 用来观察 Spring Boot 的关闭路径:
 *   SpringApplication.refreshContext() 会把 context 注册给
 *   SpringApplicationShutdownHook(它自己往 Runtime 里挂 JVM shutdown hook),
 *   由 spring.main.register-shutdown-hook 控制,默认 true,
 *   所以 JVM 收到 SIGTERM 时会走 Spring 的优雅关闭流程。
 *
 * 默认 Spring Boot 的关闭很快(关 context、跑 DisposableBean、关连接池),
 * 所以这里预期是「优雅退出」;而 javahook 那份演示的是
 * 「hook 卡住 → 拖住关机」的极端情况(模式②)。
 */
@SpringBootApplication
public class SpringBootApp {
    public static void main(String[] args) {
        SpringApplication app = new SpringApplication(SpringBootApp.class);

        // ⚠️ **不要**再叠一个 Runtime.getRuntime().addShutdownHook(...):
        //    SpringApplication.run() 自己已经注册了一个 JVM shutdown hook,
        //    再注册一个就是重复 —— 两个 hook 各自跑一遍关闭流程。
        //    这里改用事件监听来观察**同一条**关闭路径,不额外注册 hook。
        app.addListeners((ApplicationListener<ContextClosedEvent>) (ContextClosedEvent event) -> {
            System.err.println("[spring] context closed (ContextClosedEvent)");
            System.err.flush();
        });

        app.run(args);
        System.err.println("[spring] started, waiting for SIGTERM");
        System.err.flush();
        try {
            Thread.currentThread().join();
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
