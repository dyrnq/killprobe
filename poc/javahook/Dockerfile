# ── 变种 javahook ──────────────────────────────────────────
# 运行时:  OpenJDK 21 (加了一个会睡 300s 的 shutdown hook)
# 基础镜像: eclipse-temurin:21-jdk / 21-jre
# 构建上下文: poc/javahook/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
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
