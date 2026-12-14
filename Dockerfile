# 1단계: 빌드 (JDK 17 + 저장소의 Maven Wrapper)
FROM eclipse-temurin:17-jdk AS build
WORKDIR /src
# 의존성을 먼저 받아 두면, 소스만 바뀐 빌드는 이 단계의 캐시를 재사용해 빨라집니다
COPY mvnw pom.xml ./
COPY .mvn .mvn
RUN chmod +x mvnw && ./mvnw -B -q dependency:go-offline
COPY src src
RUN ./mvnw -B -DskipTests package

# 2단계: 실행 (JRE 17만 담은 작은 이미지)
FROM eclipse-temurin:17-jre
WORKDIR /app
COPY --from=build /src/target/*.jar app.jar
USER 10001
EXPOSE 8080
# 컨테이너 메모리 한도(512Mi)의 75%까지 힙으로 사용 (기본값은 25%)
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "/app/app.jar"]
