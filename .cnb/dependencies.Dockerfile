# Layer only the additional artifacts and updated Maven indexes over the
# toolchain. A Pub lock change does not rebuild or duplicate its parent.
ARG GRADLE_IMAGE
FROM ${GRADLE_IMAGE} AS warm
ARG PREWARM_WORKERS=32
ENV TRAFARCH_PUB_SEED=/opt/trafarch-pub
WORKDIR /tmp/trafarch-public
COPY pubspec.yaml pubspec.lock ./
COPY android/gradlew android/gradle.properties android/settings.gradle.kts android/build.gradle.kts ./android/
COPY android/gradle/wrapper/gradle-wrapper.jar android/gradle/wrapper/gradle-wrapper.properties ./android/gradle/wrapper/
COPY android/app/build.gradle.kts ./android/app/
COPY .cnb/gradle-repositories.init.gradle .cnb/gradle-prewarm.init.gradle .cnb/gradle_seed.py .cnb/prewarm_android.sh ./.cnb/
RUN bash .cnb/prewarm_android.sh

FROM ${GRADLE_IMAGE}
ENV TRAFARCH_PUB_SEED=/opt/trafarch-pub \
    GRADLE_RO_DEP_CACHE=/opt/trafarch-gradle/caches
COPY --from=warm /opt/trafarch-pub /opt/trafarch-pub
COPY --from=warm /tmp/trafarch-public/.extra-gradle/ /opt/trafarch-gradle/
