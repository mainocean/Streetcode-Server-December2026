# syntax=docker/dockerfile:1
# HC-35: the React client + nginx for Elastic Beanstalk (replaces the
# edge VM, HC-31). Built by Jenkins, pushed to ECR as streetcode-web.
ARG NODE_IMAGE=docker.io/library/node:20-bookworm
ARG NGINX_IMAGE=docker.io/nginxinc/nginx-unprivileged:1.30.6-alpine

# ---- build the client. Debian, not alpine: a dependency is fetched with git
FROM ${NODE_IMAGE} AS build
ARG CLIENT_REPO=https://github.com/mainocean/Streetcode-Client-December2026.git
ARG CLIENT_REF=main
WORKDIR /src
RUN git clone --depth 1 --branch "${CLIENT_REF}" "${CLIENT_REPO}" . \
 && git rev-parse HEAD > /tmp/client-commit
# npm install, not npm ci: the client repo git-ignores package-lock.json (HC-25)
RUN npm install --no-audit --no-fund && npm run build

# ---- serve: unprivileged nginx (uid 101), no shell needed at runtime
FROM ${NGINX_IMAGE}
COPY --chown=root:root nginx-main.conf /etc/nginx/nginx.conf
COPY --chown=root:root default.conf /etc/nginx/conf.d/default.conf
COPY --from=build --chown=root:root /src/dist /usr/share/nginx/html
COPY --from=build --chown=root:root /tmp/client-commit /usr/share/nginx/client-commit
# nginx-unprivileged already runs as 101; say it so scanners and readers see it
USER 101
EXPOSE 8080 8443
