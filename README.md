# wss-radio — 语音录制实时上传云端存储

边录音边分片上传，服务端聚合后写入 S3 兼容对象存储，FFmpeg 转为 MP3，支持云端回放与下载。

## 架构

```
Flutter App ──分片 HTTP(seq)──> Gin API ──> MySQL（元数据/分片状态）
                                    │
                                    ├──> S3 兼容存储（原始音频 + MP3）
                                    │
                                    └──> Redis + asynq ──> Worker ──> FFmpeg 转 MP3 ──> S3
```

- **客户端**：Flutter（`record` 流式 PCM16 录音、`dio` 分片上传、`just_audio` 回放）
- **服务端**：Go 1.26 / Gin / GORM / JWT
- **队列**：Redis + asynq（转码任务，失败自动重试 5 次）
- **存储**：任意 S3 兼容服务（RustFS / MinIO / 阿里云 OSS / AWS S3），通过 `minio-go` 访问
- **转码**：FFmpeg（Worker 依赖系统 ffmpeg/ffprobe）

## 目录

```
server/                    Go 服务端
  cmd/api                  HTTP API 入口（录音 API + Agent 控制台）
  cmd/worker               asynq 转码 Worker
  cmd/mockllm              本地 Mock LLM（联调，无外部依赖）
  cmd/fakestore            极简 S3 桩（仅本地联调，无鉴权）
  internal/config          环境变量配置
  internal/model           GORM 实体与状态枚举
  internal/repo            数据访问层（MySQL）
  internal/service         业务逻辑（认证/录音/消息/转写）
  internal/handler         HTTP 处理器与内置管理页模板
  internal/middleware      JWT 鉴权与角色校验
  internal/storage         S3 兼容对象存储客户端
  internal/queue           asynq 任务定义与入队
  internal/ffmpeg          ffmpeg/ffprobe 转码封装
  internal/mqtt            内嵌 MQTT Broker 与发布器
  internal/agent           AI 助手（见下方「AI 智能助手」）
docker-compose.yml         mysql + redis + 对象存储 + api + worker
app/                       Flutter 客户端
  lib/api                  REST 客户端
  lib/models               数据模型
  lib/services             业务服务（录音/推送/保活/会话/AI）
  lib/pages                页面
  lib/widgets              可复用组件（AI 对话框/图表/面板等）
```

### 分层约定

- **handler → service → repo** 单向依赖：handler 不含业务规则，service 不拼 SQL，repo 不感知 HTTP。
- **agent 包**内部按职责拆分：`http_*.go` 只做路由与参数解析，`runner/prompt/plan/dispatch` 负责对话编排，`tools_*.go` 是工具实现，`model/store` 是持久化。
- **Flutter** 页面仅负责装配与交互，重逻辑放在 `services`，展示组件放在 `widgets` 并保持无副作用。

## 快速启动

### 1. 基础设施

对象存储为任意 S3 兼容服务，填入环境变量：

- **RustFS**（默认，MinIO 开源继任者）：`docker run -d -p 9000:9000 -e RUSTFS_ACCESS_KEY=minioadmin -e RUSTFS_SECRET_KEY=minioadmin rustfs/rustfs:latest`
- **MinIO**（已有实例）：endpoint + AK/SK
- **云存储**：OSS/COS/AWS S3 的 endpoint + AK/SK

> MinIO 官方 Docker 镜像已停止分发。本地联调还可用项目自带的极简 S3 桩：
> `go run ./cmd/fakestore`（监听 :9000，仅用于开发验证，**切勿暴露公网**）。

```bash
docker compose up -d mysql redis s3   # s3 即 RustFS
```

国内网络拉取镜像困难时，可用镜像加速前缀（如 `docker.m.daocloud.io/`）拉取后重新 tag 为原名称。
构建服务端镜像时 apk 源可用 `--build-arg APK_MIRROR=mirrors.aliyun.com` 覆盖。

### 2. 服务端

```bash
cd server
export DB_DSN="app:app@tcp(127.0.0.1:3306)/wss_radio?charset=utf8mb4&parseTime=True&loc=Local"
export REDIS_ADDR="127.0.0.1:6379"
export JWT_SECRET="change-me"
export MINIO_ENDPOINT="127.0.0.1:9000"
export MINIO_ACCESS_KEY="minioadmin"
export MINIO_SECRET_KEY="minioadmin"
export MINIO_BUCKET="recordings"

go run ./cmd/api       # 终端 1
go run ./cmd/worker    # 终端 2（需要 ffmpeg 在 PATH 中）
```

或整体容器化：

```bash
docker compose up -d --build
```

### 3. App

已生成可直接构建的 Android/iOS 工程，APK 产物在 `dist/`：

```bash
cd app
flutter pub get
flutter build apk --release   # 国内网络先 export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
flutter run
```

默认 API 地址 `http://10.0.2.2:8080`（Android 模拟器）。真机在登录页底部改服务器地址为局域网 IP。
构建环境与依赖说明见 `app/README.md`。

## 环境变量

| 变量 | 默认值 | 说明 |
|---|---|---|
| `HTTP_ADDR` | `:8080` | API 监听地址 |
| `DB_DSN` | `app:app@tcp(127.0.0.1:3306)/wss_radio?...` | MySQL DSN |
| `REDIS_ADDR` | `127.0.0.1:6379` | Redis |
| `JWT_SECRET` | 必填 | JWT 签名密钥 |
| `JWT_EXPIRY` | `24h` | Token 有效期 |
| `MINIO_ENDPOINT` | `127.0.0.1:9000` | S3 端点 |
| `MINIO_ACCESS_KEY` / `MINIO_SECRET_KEY` | 必填 | 凭据 |
| `MINIO_BUCKET` | `recordings` | 存储桶（自动创建） |
| `MINIO_USE_SSL` | `false` | S3 是否 HTTPS |
| `DATA_DIR` | `./data` | 分片临时目录 |
| `MAX_CHUNK_BYTES` | `4194304` (4MB) | 单分片上限 |
| `PRESIGN_TTL` | `10m` | 回放/下载签名 URL 有效期 |

## 推送通知（自建 MQTT）

服务端内置 mochi-mqtt broker（默认 `:1883`），管理员通过网页后台发布推送：

- **管理后台**：`http://<服务器>:8084/admin/login`，默认 `admin / admin123`（首次启动自动创建，可通过 `ADMIN_USER`/`ADMIN_PASSWORD` 覆盖）
- **广播**：发布到 `wss-radio/all`，所有在线 App 收到
- **定向**：接收人填用户 ID，发布到 `wss-radio/user/{id}`
- **跳转配置**：`target_screen` 可选 `message`（消息列表）/ `recordings`（我的录音）/ `player`（播放页，配合 `target_id` 填录音 ID）
- App 订阅 MQTT 后弹出本地通知（High 重要级、响铃/振动），点击通知按 `target_screen` 跳转对应页面
- App 消息列表支持**未读红点**（底部 Tab 徽标 + 列表项「未读」标签），点击即标为已读并持久化
- 录音与消息列表均支持**上滑分页加载**
- **后台用户与录音**：`/admin/users` 查看用户及录音数/时长/大小，`/admin/users/{id}/recordings` 查看该用户录音，`/admin/recordings` 查看全部录音
- **后台播放与下载**：录音列表可直接播放（HTML5 `<audio>`，走 Range 流式）与下载 MP3
- **后台移动端自适应**：窄屏下表格折叠为卡片、导航横向滚动、操作按钮适配
- **后台在线列表与到达率**：管理后台实时显示在线客户端（按 userId 解析）、每次广播的 `送达数/在线数` 与到达率
- **App 未读标记**：底部「消息」标签显示未读数红点，列表未读项带红点与「未读」标签，点击即变灰；已读状态本地持久化
- **自测通知**：设置页「发送测试通知」可验证通知权限与渠道
- **手机厂商推送（FCM/APNs/小米/华为）暂未接入**；App 进程被系统杀死后 MQTT 断开，将无法实时收到，需开启保活

MQTT 相关环境变量：`MQTT_LISTEN_ADDR`（默认 `:1883`）、`MQTT_PUBLISH_URL`（默认 `tcp://127.0.0.1:1883`）、`MQTT_TOPIC`（默认 `wss-radio`）、`ADMIN_USER`、`ADMIN_PASSWORD`、`ADMIN_SECRET`。

## App 后台保活

设置页可开启「常驻后台」：

- Android 前台服务（`dataSync|remoteMessaging`，常驻通知栏），锁屏/切后台时保持上传与 MQTT 连接
- 引导「忽略电池优化」
- 国产 ROM（MIUI/EMUI/ColorOS）仍需手动允许自启动，设置页有入口

## AI 智能助手（Agent）

PostgreSQL + pgvector 驱动的企业助手，**Web 控制台** `http://<服务器>:8084/agent`，App 内「助手」Tab 同步可用。

### 能力

| 功能 | 说明 |
|---|---|
| 知识库检索 | 文档自动分块 + embedding，向量 + 全文混合召回，再用 LLM 重排；按角色控制可见知识库 |
| 业务数据库分析 | 配置只读数据源，同步表结构/注释，LLM 根据问题生成只读 SQL 并执行；结果以表格/图表展示 |
| 条件不全时澄清 | 条件缺失时模型调用 `clarify` 工具向用户提问，确认后再继续分析 |
| 常用查询示例 / 热门问题 | 可维护示例问答；高频问题自动进入推荐列表 |
| 内置工具 | `db_schema`、`sql_query`、`kb_query`、`chart`、`clarify`，可逐个开关并按角色授权 |
| 外接 MCP | 支持 stdio / HTTP 两种 MCP 服务，工具自动挂载给模型 |
| 技能 | 可新增「技能」（注入系统提示的业务规则），按角色启用 |
| 角色与权限 | admin / analyst / ops / viewer，能力项：`kb.read kb.write sql.read sql.write db.schema agent.tools mcp.manage skill.manage admin.manage` |
| 流式输出 | SSE 逐字输出（打字机效果），支持展示思考过程（reasoning_content） |
| 语音实时转文字 | WebSocket 流式听写（参考 cc-haha voice_stream 协议）：16k PCM16 二进制帧 + KeepAlive/CloseStream，服务端能量 VAD 断句输出增量 TranscriptText / TranscriptEndpoint；可接本地 faster-whisper 网关，无需云端 |
| 表格 / 图表 / 导出 | 表格渲染 + CSV 导出；chart 工具生成柱状/折线/饼图 |
| 长文压缩 | 会话超过阈值自动把早期内容摘要化，保留上下文且不撑爆窗口 |
| 记忆 | 会话历史与摘要持久化在 PG |

### 启动

```bash
docker run -d --name wss-agent-pg -p 5433:5432 \
  -e POSTGRES_USER=agent -e POSTGRES_PASSWORD=agent -e POSTGRES_DB=agent \
  pgvector/pgvector:pg16
```

服务端环境变量：

| 变量 | 说明 |
|---|---|
| `AGENT_PG_DSN` | PG 连接串（默认 `host=127.0.0.1 user=agent password=agent dbname=agent port=5433`） |
| `AGENT_LLM_BASE_URL` / `AGENT_LLM_API_KEY` / `AGENT_LLM_MODEL` | OpenAI 兼容对话模型（DeepSeek/通义/Kimi/Ollama 均可） |
| `AGENT_EMBED_BASE_URL` / `AGENT_EMBED_API_KEY` / `AGENT_EMBED_MODEL` / `AGENT_EMBED_DIM` | Embedding 服务（如硅基流动 `BAAI/bge-m3`，维度 1024） |
| `AGENT_ASR_BASE_URL` / `AGENT_ASR_MODEL` | 语音识别服务（OpenAI 兼容 `/audio/transcriptions`）；本地部署见 `scripts/local-ai/`，默认 `http://127.0.0.1:8089/v1` + `whisper-small` |
| `AGENT_ADMIN_USER` / `AGENT_ADMIN_PASS` | 首次启动创建的控制台账号（默认 `admin / agent123`） |

> 未配置或 key 无效时，Agent 模块的对话会返回上游错误，但不影响录音 API；知识库上传需要有效 embedding key。

### 本地语音转文字（faster-whisper）

`scripts/local-ai/` 提供 OpenAI 兼容的本地 ASR 网关（Python + faster-whisper，CPU int8），完全离线：

```bash
pip install faster-whisper
# 模型可用短名（自动下载，如 small）或本地快照路径
python scripts/local-ai/asr_server.py --model small --port 8089
# 或 Windows 一键启动 Ollama + ASR：
powershell -File scripts/local-ai/start-local-ai.ps1
```

App 的语音听写（助手输入框麦克风）走 **WebSocket 流式接口** `GET /api/agent/asr/stream?lang=zh&token=...`：
客户端持续发送 16kHz 单声道 PCM16 二进制帧（每 ~100ms），服务端按能量 VAD 断句，实时返回
`{"type":"TranscriptText","data":"..."}`（增量/修正文本）与 `{"type":"TranscriptEndpoint"}`（一句结束）；
`{"type":"KeepAlive"}` 保持连接，`{"type":"CloseStream"}` 结束并刷出最后一句。非流式场景仍可用
`POST /api/agent/asr` 一次性转写 WAV/MP3/WebM。

### 控制台

- 登录后左侧可切换：对话、知识库、数据源、技能与工具、MCP、用户
- 对话页支持打字机、思考折叠、表格、图表、CSV 导出、澄清问答、历史会话、角色切换
- 数据源添加后需点「同步结构」拉取表与注释，供模型参考

### App

「助手」Tab：登录 agent 账号后可流式对话、查看思考过程、表格、澄清问答、历史会话与角色切换（图表在 Web 控制台查看效果最佳）。

## API

```
POST   /api/v1/auth/register          {email,password} -> {token,user}
POST   /api/v1/auth/login             {email,password} -> {token,user}

POST   /api/v1/recordings             {title,content_type} -> recording
GET    /api/v1/recordings?page=&size= -> {items,total,page,size}
GET    /api/v1/recordings/:id         -> {recording,chunks[]}
POST   /api/v1/recordings/:id/chunks?seq=N   (body: raw bytes) -> {seq,size}
POST   /api/v1/recordings/:id/complete       -> recording
GET    /api/v1/recordings/:id/playback       -> {url}  (presigned, 可 inline 播放)
GET    /api/v1/recordings/:id/download       -> {url}  (API 流式下载)
DELETE /api/v1/recordings/:id         -> 204
GET    /api/v1/messages?page=&size=   -> {items,total,page,size}

# 管理后台（网页）
GET/POST /admin/login                  登录（Cookie 会话）
GET      /admin                        推送控制台
POST     /admin/messages               发布推送 {title,body,target_screen,target_id,recipient_id}
POST     /admin/messages/:id/delete     删除推送记录
```

回放/下载均为 **API 流式代理**（`/stream`、`/download-file`，支持 HEAD + Range），客户端只需能访问 API，无需直连对象存储。

鉴权：除 auth 与 `/healthz` 外均需 `Authorization: Bearer <token>`。

## 上传协议

1. App 录音时按 ~5 秒切 PCM16 分片（16kHz 单声道），顺序 `POST .../chunks?seq=N`
2. 服务端**按序追加**到临时文件，重复 seq 幂等、乱序返回 409（客户端按序上传 + 自动重试 3 次）
3. `complete` 时聚合文件经 S3 Multipart 上传（>16MB 自动分片），投递 asynq 转码任务
4. Worker 下载原始文件 → FFmpeg 转 128kbps MP3 → 上传 S3 → 状态置 `ready`
5. 回放/下载均返回短时效 presigned URL，前端直连对象存储，不经过 API 转发

### 断点续传

`GET /recordings/:id` 返回 `chunks[].seq`，客户端只补传缺失序号。
App 的 `resumeUpload(recordingId, filePath, contentType)` 已实现该流程。

## 数据模型

- `users`：id / email / password_hash
- `recordings`：id(uuid) / user_id / title / status(`uploading|transcoding|ready|failed`) / content_type / duration_ms / size_bytes / chunk_count / raw_object_key / mp3_object_key / error_message
- `recording_chunks`：recording_id / seq / size / sha256（唯一索引 recording_id+seq）

## APK

`dist/` 下已构建：

| 文件 | 大小 | 说明 |
|---|---|---|
| `wss-radio-0.1.0-release.apk` | 48 MB | release 版，debug 签名（可直接安装测试） |
| `wss-radio-0.1.0-debug.apk` | 408 MB | debug 版，含 JIT/调试符号 |

- 包名 `com.wssradio.wss_radio`，minSdk 23 / targetSdk 34，ABI：arm64-v8a、armeabi-v7a、x86_64
- release 版目前使用 Android debug 证书签名；上架前需在 `android/app/build.gradle` 配置正式签名
- 安装后请在登录页把服务器地址改为局域网内 API 地址

## 已知限制 / 后续

- 分片追加依赖单实例本地磁盘；多实例部署需共享存储或改为每分片直接写 S3
- 客户端 PCM 流在高采样率下流量较大（16kHz 约 32KB/s），可按需降为 8kHz
- 后台长时间录音依赖 Android 前台服务 / iOS 后台音频 entitlement，正式上架需补全
- 删除录音为软删除元数据 + 硬删对象，未实现回收站
- `cmd/fakestore` 仅供本地联调（无鉴权），生产请使用真实 S3 兼容服务

## 已验证的链路（本地实测）

注册/登录 → 建会话 → 3 片上传（含幂等重传、乱序 409）→ complete → asynq 入队 → Worker 拉取原始文件、FFmpeg 转 MP3、上传 RustFS → 状态 `ready`（duration 3030ms）→ presigned 回放返回 128kbps 44.1kHz 单声道 MP3 → 下载响应带 `attachment; filename="*.mp3"` → 跨用户访问 404、无 token 401、删除后对象清理。
