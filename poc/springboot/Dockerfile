# ── 变种 springboot ──────────────────────────────────────────
# 运行时:  Spring Boot 3.4.5 / OpenJDK 21
# 基础镜像: maven:3.9-eclipse-temurin-21 / 21-jre
# 构建上下文: poc/springboot/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
# Spring Boot 应用作为容器 PID 1
FROM maven:3.9-eclipse-temurin-21 AS build
WORKDIR /src
COPY pom.xml .
COPY src ./src
RUN mvn -q -B -DskipTests package

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /src/target/sleepboot-0.0.1.jar app.jar
ENTRYPOINT ["java", "-jar", "app.jar"]
