# syntax=docker/dockerfile:1
ARG FLUTTER_IMAGE=ghcr.io/instrumentisto/flutter:3.41.6
ARG FLUTTER_BUILD_PLATFORM=linux/amd64
ARG NGINX_IMAGE=nginxinc/nginx-unprivileged:1.28-alpine

FROM --platform=${FLUTTER_BUILD_PLATFORM} ${FLUTTER_IMAGE} AS compile
WORKDIR /app
COPY pubspec.yaml pubspec.lock ./
RUN flutter pub get --enforce-lockfile
COPY lib/ lib/
COPY assets/ assets/
COPY web/ web/
COPY deploy/build-web.dart deploy/

ARG SUPABASE_URL=""
ARG SUPABASE_PUBLISHABLE_KEY=""
ARG BAKERY_NAME="The Neighbourhood Bakery"
ARG BAKERY_WHATSAPP=""
ARG REQUIRE_CONNECTED_BACKEND="true"
ARG ENABLE_COUPONS="false"
ARG ENABLE_RAZORPAY="false"
ARG ENABLE_PUSH_NOTIFICATIONS="false"
ARG ENABLE_CAMERA_SCANNER="false"
ARG BAKERY_FIREBASE_PROJECT_ID=""
ARG BAKERY_FIREBASE_MESSAGING_SENDER_ID=""
ARG BAKERY_FIREBASE_WEB_API_KEY=""
ARG BAKERY_FIREBASE_WEB_APP_ID=""
ARG BAKERY_FIREBASE_WEB_VAPID_KEY=""
RUN dart deploy/build-web.dart

FROM ${NGINX_IMAGE} AS runtime
COPY --chmod=644 deploy/default.conf /etc/nginx/conf.d/default.conf
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s \
  CMD wget -q -O /dev/null http://127.0.0.1:8080/healthz || exit 1

FROM runtime AS prebuilt
COPY --chown=101:101 build/web/ /usr/share/nginx/html/

FROM runtime AS web
COPY --from=compile --chown=101:101 /app/build/web/ /usr/share/nginx/html/
