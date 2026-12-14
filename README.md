# IPBot Action

公开仓库：`oldbaby5566/ipbot-action`。业务源码分别保存在 `ipbot-server` 和 `ipbot-web`。生产环境在同一台源站运行 Next.js standalone 和 Rust 两个容器。浏览器通过 `api.ipbot.net` 访问公开 API，Next.js 通过共享 Unix 域套接字读取 IP 报告。两个组件分别发布。

## 生产环境 Secrets

在 GitHub 仓库 Settings → Environments 中使用现有的 `prod` 环境。Web 与 Server 共用源站 SSH 配置。

## 发布入口

在本仓库执行；backend/web 保留同名转发入口：

GitHub workflow 的 Server 构建与 SSH 配置分别调用 `make build-server` 和 `make configure-ssh`。Web 产物由 `deploy/web.sh` 在源站加载。

```sh
make deploy                      # 前后端一起发布，Action 中 Web 与 Server 并发部署
make deploy-server               # 仅 API Server
make deploy-web                  # 仅 Next.js Web 容器
make deploy DRY_RUN=true         # 仓库预检与计划，不构建、不发布
make deploy-web DRY_RUN=true
make deploy-test                 # 本地部署契约测试，不连接服务器或 Docker
```

`deploy` 同时检查、升级、提交和推送 Backend 与 Web（源码标签分别为 `deploy-server-<version>`、`v<version>`），再向 Action 仓库推送一个 `deploy-all-<version>` annotated tag，annotation 同时带 `backend_ref` 和 `web_ref`。workflow 中 `web` 与 `server` job 并行运行：Web 与 Server 各自构建并部署；Server Release 名称与触发标签相同（`deploy-all-<version>`）。任一源码检查失败时两边都不提交、不打标签。

`deploy-server` 只检查、升级、提交和推送 Backend，创建 `deploy-server-<version>` 源码标签，再向 Action 仓库推送同名 annotated tag，通过 `push.tags` 触发 `deploy.yml`。不读取、检查或升级 Web 仓库。

`deploy-web` 只检查、升级、提交和推送 Web，创建 `v<version>` 源码标签，再向 Action 仓库推送 `deploy-web-<version>` annotated tag，触发同一 workflow。不读取、检查或升级 Backend 仓库。Web 在 Runner 构建 Docker 镜像，将镜像和部署配置经 SSH 送到源站，只更新 Web 容器。

Action 标签指向已发布的 Action `main` HEAD，annotation 为包含 `target`、`version`、`backend_ref`、`web_ref`、`expected_action_sha` 的单行 JSON。workflow 校验标签名称、版本、Action SHA 和所选源码的完整 40 位 SHA，按精确提交构建。

本地发布入口保留各自的发布检查：Server 使用 Cargo fmt、Clippy、tests 和 Backend `make test-db`（PostgreSQL 回归）；Web 使用 install、typecheck、lint、build、test。检查失败时不提交或推送发布标签。

Server 与全量发布需要本机 PostgreSQL 在运行：默认使用 Backend `.env.dev` 的本机 `DB_URL`（角色需 CREATEDB，每个测试独立建库，不动开发数据），也可用 `IP_TEST_DB_URL` 指定。两者都没有时在任何检查与 Git 操作前退出。确实无法连接测试库时显式加 `SKIP_TEST_DB=true` 跳过，发布器会打印提示。Web 发布不需要。

Action 仓库必须干净，且 HEAD 等于已发布的 `origin/main`。本地发布器只检查所选源码仓库和 Action 仓库的状态，要求源码分支不落后于 origin。`DRY_RUN=true` 仍会读取 Git 状态和 fetch 仓库信息，但不执行检查、版本修改、提交、push、tag 或触发 workflow。

首次启用标签发布前，先将本次 workflow 和 Make 变更提交、推送到 Action `main`，再执行发布命令。

## GitHub 配置

| 位置 | 名称 | 用途 |
| --- | --- | --- |
| Environment `prod` secret（也可用 Repository secret） | `GH_TOKEN` | checkout 所选的私有源码仓库；应有 `ipbot-server` / `ipbot-web` 的 Contents read 权限，仅供 CI 使用 |
| Environment `prod` secret | `DEPLOY_HOST` | 直连源站的服务器 IP 或域名，不使用 Cloudflare 代理地址 |
| Environment `prod` secret | `DEPLOY_USER` | SSH 登录用户名 |
| Environment `prod` secrets | `DEPLOY_SSH_KEY`、`DEPLOY_KNOWN_HOSTS` | Server 部署私钥和已确认的 host key |

两个组件都使用 GitHub Environment `prod`。SSH 连接共用 `DEPLOY_HOST`、`DEPLOY_USER`、`DEPLOY_SSH_KEY` 与 `DEPLOY_KNOWN_HOSTS`，默认端口为 22。

首次部署 Web 前，在源站创建可由部署用户写入的 `/opt/one-ip/web`，并安装覆盖 `ipbot.net` 和 `www.ipbot.net` 的源站证书，路径见 [Web Nginx 配置](../web/deploy/nginx.conf)。API 的 Nginx 配置提供 Cloudflare 来源校验和 API upstream。Web 容器健康后会安装主站配置并重载 Nginx。确认源站就绪后，将主域及 `www` 的 DNS 指向源站并保持 Cloudflare 代理。现有线上域名需要单独切换。

Web 和 Server 的部署脚本在启动新版容器前会自动创建或复用外部卷 `ipbot-report-socket`。两份镜像都预置 `/run/ipbot` 目录，属主与组为 `10001:10001`，权限为 `0750`。仅 Rust 可写入该目录，Web 通过附加组访问 `report.sock`。同一台主机上运行多套环境时，在各环境的两个远端部署进程中使用同一个独立的 `IPBOT_REPORT_VOLUME` 值。

首次切换需先更新 Action，再同时发布前后端。Web 切换前会用新版容器的运行身份连接套接字，最多等待 15 分钟，失败时保留旧 Web。若 Server 先上线，版本混用期间报告可能暂时不可用。两个任务完成后应单独确认报告首屏和刷新。

默认 workflow 权限为 `contents: read`，仅 Server 的 Release job 使用 `contents: write`，通过 GitHub 自动提供的 `GITHUB_TOKEN` 向本 Action 仓库发布 Release。Web 经 SSH 上传校验过的镜像和配置。Web job 与 Server 部署 job 分别使用 job 级 concurrency group `one-ip-web-prod`、`one-ip-server-prod`：同一组件的发布串行，前后端之间（包括 `deploy-all` 内部）并发。

本机发布只通过各仓库 `origin` 的 SSH 认证推送源码和 Action 标签，需要所选源码仓库与 Action 仓库的推送权限，不使用本地 API Token、`gh` 登录凭据或 Git HTTPS credential helper。CI 的 `GH_TOKEN` 和 SSH Secrets 保存在 GitHub。公开仓库的 workflow 日志和 Server Release 产物均公开，不能将业务环境文件、凭据或数据库内容放入产物。


## Server 产物与部署

Server job 只 checkout Action 和 Backend。在 Bookworm 容器编译 Rust，复用 Cargo registry、git、target 和字体缓存，再将二进制与校验过的字体打包为 `linux/amd64` 运行镜像，不安装 pnpm、不构建或打包 Web。

公开 Release `deploy-server-<version>` 只包含 `server-image.tar.gz`、`docker-compose.yml`、`nginx.conf` 和 `checksums.txt`。SSH 仅传部署指令及清单 SHA256；服务器从 Release 下载，校验清单与全部产物后加载镜像、执行 Compose、检查回环 `/readyz`；就绪后若 `nginx.conf` 与服务器上的 `/etc/nginx/conf.d/api.ipbot.net.conf` 不同，备份旧文件到 `deployments/<version>/nginx.previous.conf`，安装新配置并执行 `nginx -t` 与 `systemctl reload nginx`（非 root 用户需要免密 sudo）；`nginx -t` 失败时恢复旧配置并回滚 Server。随后切换 `deployments/current`。不含 `nginx.conf` 的旧 Release 不改动 nginx。失败时先输出容器状态和最近 100 行日志，再沿用之前的 manifest、release.env 和镜像 ID 恢复 Server；失败与历史版本目录保留用于排查，不自动覆盖。

Server 不提取 Web、不切换 `web/current`，也不检查首页或 Web revision。Compose 不再挂载 `./web`，并显式设置 `WEB_DIST_DIR: ""`，覆盖旧 `.env` 里的静态目录值。旧 Web 目录不由发布脚本删除。API 只绑定回环 HTTP 端口，由 Nginx 的 `api.ipbot.net` 入口转发；`APP_PUBLIC_URL` 仍表示受信任的前端 Origin `https://ipbot.net`，不是 API 域名。

服务器保留 `/opt/one-ip/.env`、`data` 和数据库网络，需 Linux、Bash、curl、GNU coreutils、Docker Compose v2。首次发布前准备可由 uid/gid 10001 写入的 `data` 目录、PostgreSQL／Redis 配置与现有数据库网络；本发布器不创建数据库、网络、DNS 或 TLS。基础清单不开放额外探针端口，DNS／STUN 使用独立的 `docker-compose.probes.yml`。

远端清单保存在 `deployments/<version>`，排查时可使用：

```sh
cd /opt/one-ip
docker compose --project-directory "$PWD" --env-file .env \
  --env-file deployments/current/release.env -p one-ip \
  -f deployments/current/docker-compose.yml ps
```

目录锁只由对应发布的 owner 释放；SSH 中断遗留锁时，先确认没有发布正在运行，再人工处理。首次从非托管容器迁移且没有旧 manifest 时，只能以当前 Compose 配置恢复旧镜像，不能恢复未纳入管理的旧配置。

## 已发布 Release 恢复

正常发布统一使用 `deploy-server` 或 `deploy-web` 触发 GitHub Action。本地不再提供镜像构建、SSH 传镜像、registry 部署、Stage 部署或 `publish-web` 入口。

`publish-server` 只部署已存在的公开 Release，必须同时提供版本和可信的 `checksums.txt` SHA256；它不提交源码、不构建镜像，也不触发 workflow。镜像 `one-ip:<version>` 和 Release 标签 `deploy-server-<version>` 由版本自动推导。

```sh
make publish-server DEPLOY_VERSION=<version> DEPLOY_CHECKSUM=<trusted-sha256>
```

SSH 别名 `DEPLOY_HOST` 默认 `ipbot`，可覆盖为已配置的 SSH 主机；`DEPLOY_DIR` 默认 `/opt/one-ip`，HTTP 端口 `DEPLOY_PORT` 默认 `27528`，Compose 项目和容器名 `DEPLOY_NAME` 默认 `one-ip`。`DRY_RUN=true` 只打印计划，不连接服务器。执行器不覆盖远端 `.env` 或根目录旧 Compose，仍执行 Release 校验、部署锁、健康检查和失败回滚。

若源码已推送而 Action 标签推送失败，直接重试推送本地已创建的 Action 标签，无需重新升级版本：

```sh
git push origin refs/tags/deploy-server-<version>  # Web 使用 deploy-web-<version>
```

workflow 已触发但执行失败时，在 GitHub Actions 中重新运行失败的 jobs。Server Release 和远端版本目录不覆盖；Web 失败时恢复之前的容器和站点配置，成功后更新 `/opt/one-ip/web/current`。
