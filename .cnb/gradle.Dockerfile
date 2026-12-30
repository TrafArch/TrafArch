ARG SDK_IMAGE
FROM ${SDK_IMAGE} AS tools
ENV TRAFARCH_GRADLE_SEED=/opt/trafarch-gradle
WORKDIR /tmp/trafarch-public
COPY android/gradlew android/gradle.properties android/settings.gradle.kts android/build.gradle.kts ./android/
COPY android/gradle/wrapper/gradle-wrapper.jar android/gradle/wrapper/gradle-wrapper.properties ./android/gradle/wrapper/
COPY .cnb/gradle-repositories.init.gradle .cnb/gradle_seed.py .cnb/prewarm_gradle.sh ./.cnb/
RUN bash .cnb/prewarm_gradle.sh

FROM ${SDK_IMAGE}
ENV TRAFARCH_GRADLE_SEED=/opt/trafarch-gradle
COPY --from=tools /opt/trafarch-gradle /opt/trafarch-gradle
