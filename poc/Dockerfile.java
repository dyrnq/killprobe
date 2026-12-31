# 纯 Java main 作为容器 PID 1
FROM eclipse-temurin:21-jdk AS build
WORKDIR /src
COPY src/Sleep.java .
RUN javac Sleep.java

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /src/Sleep.class .
ENTRYPOINT ["java", "Sleep"]
