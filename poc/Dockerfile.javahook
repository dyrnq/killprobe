# 带 shutdown hook 的 Java 应用作为容器 PID 1
#
# 和 Dockerfile.java 的唯一区别:注册了一个会睡 300s 的 shutdown hook。
# JVM 本身是有 SIGTERM handler 的 → 信号递送得到 → JVM 跑 hook → hook 卡住
# → 容器停不掉。这是「模式②:信号递送到了但不退出」,--init 治不了。
FROM eclipse-temurin:21-jdk AS build
WORKDIR /src
COPY src/SleepHook.java .
RUN javac SleepHook.java

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /src/SleepHook.class .
ENTRYPOINT ["java", "SleepHook"]
