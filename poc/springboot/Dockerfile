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
