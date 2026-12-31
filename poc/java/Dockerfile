# ── 变种 java ──────────────────────────────────────────
# 运行时:  OpenJDK 21 (纯 main)
# 基础镜像: eclipse-temurin:21-jdk / 21-jre
# 构建上下文: poc/java/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
# 纯 Java main 作为容器 PID 1
FROM eclipse-temurin:21-jdk AS build
WORKDIR /src
COPY src/Sleep.java .
RUN javac Sleep.java

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /src/Sleep.class .
ENTRYPOINT ["java", "Sleep"]
