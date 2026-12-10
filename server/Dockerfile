# syntax=docker/dockerfile:1

FROM golang:1.26-alpine AS builder
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/api ./cmd/api \
 && CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/worker ./cmd/worker

FROM alpine:3.22
# APK_MIRROR can be overridden at build time for restricted networks,
# e.g. --build-arg APK_MIRROR=mirrors.aliyun.com
ARG APK_MIRROR=dl-cdn.alpinelinux.org
RUN sed -i "s#dl-cdn.alpinelinux.org#${APK_MIRROR}#g" /etc/apk/repositories \
 && apk add --no-cache ffmpeg ca-certificates tzdata \
 && addgroup -S app && adduser -S app -G app
WORKDIR /app
COPY --from=builder /out/api /app/api
COPY --from=builder /out/worker /app/worker
RUN mkdir -p /app/data && chown -R app:app /app
USER app
EXPOSE 8080
CMD ["/app/api"]
