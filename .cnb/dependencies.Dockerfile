# CNB's SDK cache supplies the exact base image name and includes it in this key.
ARG SDK_IMAGE
FROM ${SDK_IMAGE} AS warm
ENV TRAFARCH_PUB_SEED=/opt/trafarch-pub \
    TRAFARCH_GRADLE_SEED=/opt/trafarch-gradle
WORKDIR /tmp/trafarch-public
COPY pubspec.yaml pubspec.lock ./
COPY android/gradlew android/gradle.properties android/settings.gradle.kts android/build.gradle.kts ./android/
COPY android/gradle/wrapper/gradle-wrapper.jar android/gradle/wrapper/gradle-wrapper.properties ./android/gradle/wrapper/
COPY android/app/build.gradle.kts ./android/app/
COPY .cnb/gradle-repositories.init.gradle .cnb/gradle-prewarm.init.gradle .cnb/prewarm_android.sh ./.cnb/
RUN bash .cnb/prewarm_android.sh

FROM ${SDK_IMAGE}
ENV TRAFARCH_PUB_SEED=/opt/trafarch-pub \
    TRAFARCH_GRADLE_SEED=/opt/trafarch-gradle \
    GRADLE_RO_DEP_CACHE=/opt/trafarch-gradle/caches
COPY --from=warm /opt/trafarch-pub /opt/trafarch-pub
COPY --from=warm /opt/trafarch-gradle /opt/trafarch-gradle
