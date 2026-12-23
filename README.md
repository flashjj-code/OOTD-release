# OOTD

单仓，Node 24、pnpm 12。根目录运行。

```powershell
pnpm.cmd install --frozen-lockfile
pnpm.cmd test
pnpm.cmd build
pnpm.cmd start
```

Hono 同时提供 API 和 web/dist。默认 0.0.0.0:3210。Windows 保留端口导致 EACCES 时自动尝试 13210。固定端口可先设 `$env:PORT='13210'`，显式配置失败直接报错。只在可信局域网运行，HTTP 无登录。请为电脑保留固定局域网 IP 或使用能解析的主机名，如 `http://电脑名.local:13210`（“电脑名”换成你的电脑名）。手机和电脑同 Wi-Fi，Safari 分享或 Chrome 菜单添加到主屏幕。无 Service Worker。三个主页面：灵感库、我的衣橱、添置参考。识别设置仅在本机（localhost）显示。

- 测试和构建会从已安装的 imgly 1.4.5 包复制 small 模型、资源清单和上游许可至 models/，该目录仅保留在本机。需要保留 node_modules、scripts 和 models。预览返回后按单队列启动独立短时推理进程，限制网络调用，15 秒超时终止。主服务只开一个端口。进程重启时未完成的已存单品沿用预览，未确认草稿 24 小时后清理。
- 管理员 PowerShell 可执行 `./scripts/install-autostart.ps1` 注册当前用户 S4U 启动任务，固定端口 13210。可传入 `-TsHost home.demo.ts.net` 或设置 `OOTD_TS_HOST` 指定唯一的 Tailscale Serve 主机名，省略时仅允许本机和局域网访问。卸载用 `./scripts/uninstall-autostart.ps1`。先关闭手动启动的服务。任务不储存密码，受本机批处理登录权限限制。
- 根目录 data/ 存 SQLite 和图片。可通过 OOTD_DATA 指向独立目录。北京时间 03:30 每日热备，错过后当日启动补做，保留最近 14 个自然日。运行中的服务可用 `pnpm.cmd backup` 或 POST /api/admin/backup 手动触发。快照含数据库及引用图片，含敏感设置，勿共享。恢复时先停服务，将 data/backups/YYYY-MM-DD 的 ootd.db 和 uploads 整体复制到新空目录，设置 OOTD_DATA 为新目录后重新启动，原目录保留。

## 接口

路径前缀为 /api。数据均为 JSON，图片上传用 multipart/form-data 的 file 字段，整个请求上限 25 MiB。返回的 uploads/ 路径以站点根目录为基准。

| 方法与路径 | 用途 |
|---|---|
| GET /health、/options | 健康检查、预设色、层、历史款式 |
| GET、PATCH、PUT /settings | season、baseUrl、model、enabled、只写 apiKey。只返回 hasApiKey 和 keyLast4，短密钥隐藏。GET 含主机名及地址 |
| POST /wardrobe/analyze、/looks/analyze | 返回 draftId 和预览，轮询 GET /drafts/:id 读取 suggestion、recognizing、cutout_status 和图片。DELETE /drafts/:id 放弃 |
| GET、POST /wardrobe | 列表或确认入库。提交 draftId、layers、style_type、color_name、可选 fit、自定义色必填 color_hex |
| GET、PUT、DELETE /wardrobe/:id | 详情、全字段编辑（不带 draftId）、删除 |
| GET /looks?season=winter、POST /looks | 乱序列表或提交 draftId、season、slots。槽位用单个 layer 替代 layers |
| GET、PATCH、PUT、DELETE /looks/:id | 匹配详情及候选、更新 season 或完整 slots（保留原槽位须带 id）、删除 |
| PUT、DELETE /slots/:id/override | 提交 wardrobe_item_id，null 主动标缺，DELETE 恢复自动 |
| POST /settings/test | 仅本机，用已保存配置请求网关 /models，返回 ok |
| POST /shopping/scan | 提交 season，按不同灵感套数降序 |

季节为 summer、winter、spring_autumn。层为 outer、mid、inner、bottom、shoes、bag、accessory。

## Vision

默认关闭。仅电脑本机通过 127.0.0.1 或 localhost 修改视觉配置，手机可改季节。本机 Magpie 默认基址 http://127.0.0.1:3425/v1，自动拼接 /chat/completions。启用前需确认模型视觉能力、费用和照片传输范围，网关可能转发到外部。可设置 VISION_BASE_URL、VISION_MODEL、VISION_API_KEY、VISION_ENABLED=true，SQLite 设置优先。变更基址前先清空原密钥并停用，或同时提交新密钥。禁止跳转。确认后才写入业务表，识别失败只从透明抠图前景提色。

测试中的 shirt.heic 为程序绘制并编码的酒红色衣服，无私人照片。Vision 用本机 HTTP 模拟。性能测试只计匹配与扫描计算，不含 UI 和网络。
