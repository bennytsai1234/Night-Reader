# 夜读 PC 本地书库服务

Night-Reader 附带的 Windows 本地书库模块：扫描本机多个文件夹，整理 TXT / EPUB / 漫画 / 压缩包 / 可转换文档，提取或生成封面、自动分类、去重、生成二维码并通过同一 WiFi 把书传送到手机「夜读」App。

模块位于 `pc_service/`，使用 Python FastAPI + SQLite + 本地静态 Web UI，与 Flutter App 构建完全独立，不参与 `flutter build`。

## 快速开始（Windows）

要求 Python 3.11+（在 3.12 测试）。

```powershell
cd pc_service
.\start.ps1
```

或双击 `start.bat`。脚本首次运行会创建 `.venv` 并安装 `requirements.txt`，之后直接启动服务。

手动运行：

```powershell
cd pc_service
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
.\.venv\Scripts\python.exe run.py
```

启动后终端会打印本机与局域网地址，例如：

- 本机 Web UI：`http://127.0.0.1:8765`
- 手机访问：`http://192.168.1.10:8765`

默认监听 `0.0.0.0:8765`（同时绑定本机与局域网）。常用参数：

```powershell
.\start.ps1 --port 8765 --data-dir D:\NightReaderData --folder D:\Books --folder E:\Novels
```

- `--host`：默认 `0.0.0.0`，只允许本机时用 `127.0.0.1`（此时手机无法连接；启动日志与 `/api/health` 会明确警告「手机扫码无法访问」）。
- `--port`：默认 `8765`。
- `--data-dir`：服务数据目录，默认 `pc_service/.data`（放 `library.nrlib` 与可选的 `config.json`、`snapshots/`）。
- `--library`：直接指定 `.nrlib` 书库容器路径（例如移动硬盘上的 `E:\NightReader\library.nrlib`）；默认 `<data-dir>/library.nrlib`。
- `--folder`：可重复；启动时确保加入书库（不会自动扫描，需点「扫描书库」）。
- `--public-base-url`：生成二维码/深链的地址，例如 `http://192.168.1.10:8765`；默认自动探测局域网 IP。

可用环境变量配置：`PC_SERVICE_DATA_DIR`、`PC_SERVICE_HOST`、`PC_SERVICE_PORT`、`PC_SERVICE_PUBLIC_BASE_URL`、`PC_SERVICE_LAN_IP`、`PC_SERVICE_TRANSFER_TTL_SECONDS`、`PC_SERVICE_TRANSFER_MAX_BYTES`、`PC_SERVICE_TRANSFER_EXTENSIONS`、`PC_SERVICE_MAX_ARCHIVE_DEPTH`、`PC_SERVICE_MAX_EXTRACT_BYTES`、`PC_SERVICE_MAX_EXTRACT_FILES`、`PC_SERVICE_MAX_ARCHIVE_ENTRIES`、`PC_SERVICE_SCAN_WORKERS`（默认 `min(8, CPU)`）、`PC_SERVICE_ZSTD_LEVEL`（默认 4）、`PC_SERVICE_DELETE_ORIGINALS`（默认关闭）、`CALIBRE_EBOOK_CONVERT`、`PC_SERVICE_AI_*`。扫描与 AI 配置也可写在数据目录的 `config.json` 的 `scan` / `ai` 段。

### Windows 防火墙

手机要访问电脑，需允许 TCP 8765 端口通过 Windows 防火墙（专用网络）：

1. 首次启动时 Windows 弹出「Windows Defender 防火墙已阻止此应用的某些功能」时，勾选「专用网络」并允许。
2. 或管理员 PowerShell 手动放行：

```powershell
New-NetFirewallRule -DisplayName "NightReader PC Library 8765" -Direction Inbound -Protocol TCP -LocalPort 8765 -Action Allow -Profile Private
```

3. 确认电脑与手机在同一 WiFi、路由器未开启「AP 隔离 / 客户端隔离」，并允许 Python 使用专用网络。

> 安全提示：Web UI 与 API 面向可信的局域网，没有登录鉴权；只绑定到家庭/个人专用网络，不要在公共 WiFi 或不可信网络启动。手机上传链接使用一次性随机 token（默认 5 分钟、仅限单本书），Web UI 本身没有鉴权。Windows 专用网络以外的配置请在系统防火墙限制来源。

## 支持格式

| 类型 | 扩展名 | 处理方式 | 可直接上传到手机 |
| --- | --- | --- | --- |
| 文本 | `.txt` | 自动识别编码（UTF-8/UTF-16/GB18030/Big5/Shift-JIS 等），提取书名/作者/简介头部元数据、侧车封面、字数、文本指纹 | 是 |
| 电子书 | `.epub` | 解析 OPF 书名、作者、简介、主题（分类/标签）、系列、封面、正文统计；识别 `meta` 状态 | 是 |
| 漫画 | `.cbz`，以及仅含图片（可带 `ComicInfo.xml`）的 `.zip` | 读取 `ComicInfo.xml`，按自然顺序第一张图片作封面；`word_count=0` | 是（格式记为 `cbz`） |
| 压缩包 | `.zip`（非漫画）、`.rar`、`.7z`、`.tar`、`.tar.gz`/`.tgz`、`.tar.bz2`/`.tbz2`、`.tar.xz`/`.txz` | 临时解压到 `data/tmp/` 后递归发现书与嵌套压缩包，入库到 `.nrlib` 后清理临时文件；可选在入库并校验后删除源文件（`scan.delete_originals`，默认关闭） | 不适用（解压出的书按其自身格式） |
| 仅元数据 / 可转换 | `.mobi`、`.azw3`、`.azw`、`.docx`、`.fb2`、`.pdf` | 入库并提取可得的元数据（DOCX/FB2 含字数与文本指纹，MOBI EXTH 元数据，PDF 标题/作者尽力解析）；书籍本身不直接上传 | 有 Calibre `ebook-convert` 时自动/手动转成 EPUB 后可上传；没有则标「需转换/不可上传」 |

压缩包细节：

- 中文文件名编码：兼容 Windows 压缩软件常见的 GBK/GB18030、Big5、Shift-JIS 与 UTF-8，不会因未设 UTF-8 标志而乱码。
- 路径安全：拒绝 `../`、绝对路径、符号链接，解压前校验上限，防止 zip slip / 压缩炸弹。默认限制：单个压缩包最多 5000 个文件、20000 个条目、解压后 4 GiB；可通过环境变量调整。
- 嵌套上限：`PC_SERVICE_MAX_ARCHIVE_DEPTH` 默认 `2`（顶层压缩包 + 1 层嵌套）；更深的嵌套包不解压，在扫描报告记为 `nested_too_deep`。
- 加密（密码）压缩包：跳过整个压缩包，在扫描报告记为 `password_protected`，不中断其余扫描。
- RAR 需要本机安装 UnRAR / 7-Zip / bsdtar 之一供 `rarfile` 调用；缺少工具时在扫描报告记为 `extract_tool_missing`。
- 解压结果按压缩包 SHA-256 缓存，重复扫描不重复解压；源文件永远不会被修改或删除。
- MOBI/AZW3 暂不解析内嵌封面，可用同名侧车封面（`书名.jpg` 等）；PDF 不做全文/封面渲染，仅记录元数据并支持侧车封面。

### Calibre 转换

服务会自动查找 `ebook-convert`（`CALIBRE_EBOOK_CONVERT`、PATH 或常见安装目录 `C:\Program Files\Calibre2\ebook-convert.exe`）。`CALIBRE_EBOOK_CONVERT` 也可以是带参数的完整命令（例如 `"C:\Python312\python.exe" fake_convert.py`）。

- 扫描时：可转换格式若找到 Calibre 标记 `convertible`（可转 EPUB），否则标记 `needs_conversion`（UI 显示「需转换/不可上传」）。
- 在详情点「转换为 EPUB」或点「发送到手机」时自动转换，产物作为 EPUB blob 写入 `.nrlib` 容器（不再生成外部转换文件），源文件保留；成功后状态变为 `ready`，发送的是容器里的转换后 EPUB，`sha256`/`size` 为转换后文件的值。
- 转换失败标记 `conversion_failed` 并记录错误摘要，可重试；不会删除源文件。

## 元数据与字数规范

- **书名 / 作者 / 简介**：优先取文件内元数据（EPUB OPF、DOCX core、FB2、MOBI EXTH、`ComicInfo.xml`、TXT 文件头 `书名：/作者：/简介：`），缺失时用文件名解析：支持 `《书名》`、`作者：xxx`、`书名 - 作者`、方括号元数据标签 `[完结]`、`[玄幻]` 等。简介会清理 HTML、压缩空白，最多保存 5000 字符。
- **封面**：EPUB 内嵌封面（`meta name="cover"`、`properties="cover-image"` 或文件名含 cover 的图片）、CBZ 第一张图片、DOCX 缩略图（若有）、以及侧车封面 `<同名>.jpg/.jpeg/.png/.webp` 或 `<同名>.cover.*`；非法图片内容会被忽略。侧车简介 `<同名>.intro.txt` / `<同名>.description.txt` 在正文无简介时使用。
- **字数（CJK 规范）**：`text_stats` 先对正文做 NFKC + casefold：
  - 每个 CJK 表意字符（基本区 `U+4E00–9FFF`、扩展 A/B/C/D/E/F/G、兼容区 `F900–FAFF`、`2F800–2FA1F`、`〇`）计 1 字；
  - 每个非 CJK 字母/数字连续串（如 `hello`、`123`）计 1 个词；标点与空白不计。
  - 例：`你好世界 hello world 123` = 7。TXT/EPUB/DOCX/FB2 有正文统计；漫画与 MOBI/PDF 等记为 0（未知）。
- **状态**：`serializing`（连载中）、`completed`（已完结）、`unknown`（未知）。优先识别 EPUB/DOCX/ComicInfo 元数据与文件名标签；先匹配连载关键词（含「未完结」「连载中」等），再匹配完结关键词（「完结」「全本」「completed」等），避免把「未完结」误判为完结。默认 `unknown`。
- **文本指纹**：对规范化后的所有字母/数字/CJK 字符（忽略空白、标点、大小写、全半角）做 SHA-256。同书 TXT 与 EPUB 正文一致时指纹相同。仅 TXT/EPUB/DOCX/FB2 计算。

## 去重规则

扫描完成后对全库重新计算重复组：

1. `sha256`：文件字节完全一致；
2. `text_fingerprint`：规范化文本指纹一致（同书不同格式，例如 TXT 与 EPUB）；
3. `title_author`：规范化书名 + 作者一致（书名去空白/标点/大小写后至少 2 个字符；作者会去掉「作者：」前缀与「著/编/译」后缀，缺失或 Unknown 的作者仅在双方都缺失时匹配；若同一书名只有一个已知作者，缺失作者副本会归入该组）。

EPUB 文本指纹会跳过导航/目录页；不同版本的前置页或插图说明仍可能让指纹不同，此时可由书名/作者规则或手动「设为保留版本」处理。

### 自动去重清理

- Web UI「重复管理」可先「预览清理（Dry-run）」或直接「自动清理重复」；也可用 `POST /api/duplicates/auto`（JSON：`{"dry_run": false, "vacuum": false, "sync": false}`，后台异步，`sync=true` 同步返回报告），状态与最近报告在 `GET /api/duplicates/auto`。扫描设置 `scan.auto_dedupe`（默认关闭，环境变量 `PC_SERVICE_AUTO_DEDUPE`）可在扫描后自动执行。
- 每组按确定性评分选出最佳副本：内容完整度（字数/章节数/最新章节）、质量（文本编码、是否空文本/乱码/广告等质量标记）、元数据完整度（封面、分类、简介、作者、状态、字数）、格式优先级（有效 EPUB > TXT > CBZ > 其他可转换格式）、完整性与文件大小；同分保留较新记录，手动「设为保留版本」会锁定不被替换。
- 配置 OpenAI 兼容 AI 后，仅在确定性评分接近的歧义组调用 AI 裁决（只发送候选 id、书名、作者、格式、大小、字数、章节数、最新章节、简介片段与质量标记，绝不发送全文/正文/路径）；响应必须是严格 JSON `{"chosen_id": <候选 id>}` 且属于该组，结果缓存于 `dedupe_ai_cache`。未配置 AI 时报告 `AI未配置` 并只用确定性评分；请求失败或返回非法结果也回退确定性评分。
- 清理前确认保留副本与内容 blob 已提交；每批事务内删除其余书籍记录与关联传输 token，最后回收孤立 blob（可加 `vacuum=true` 压缩容器）。同一组永远至少保留一本；缺失 blob 的组整体跳过，不删除任何副本。操作记录到 `dedupe_runs` 并可重复执行（幂等）。

重复组内自动选出「保留版本」（`is_primary=1`），其余记录保留并标记 `duplicate_of` 与 `dup_reasons`（`sha256`、`text_fingerprint`、`title_author`）。最佳格式优先级：`EPUB > TXT > CBZ > AZW3 > MOBI > FB2 > DOCX > PDF > 其他`，同格式再比较封面/简介/作者/字数/文件大小。Web UI「重复管理」可按组查看并手动「设为保留版本」（`primary_locked`，重扫后保持）。

## 分类与标签

共享分类体系固定放在仓库根目录：`shared/taxonomy/book_taxonomy.json`（App 端使用同一路径）。结构：

```json
{
  "version": 1,
  "categories": [{"id": "...", "name": "玄幻", "children": [{"name": "东方玄幻", "children": []}]}],
  "tags": ["系统", "穿越", "..."],
  "rules": [{"id": "...", "category": "玄幻/东方玄幻", "keywords": ["斗破", "..."], "tags": ["升级流"]}],
  "status_keywords": {"completed": ["完结", "..."], "serializing": ["连载", "..."]}
}
```

- 15 个一级大类（玄幻、仙侠、武侠、都市、历史、科幻、悬疑、言情、游戏、体育、军事、诸天无限、轻小说、现实、其他），共 126 个分类节点（二级为主、部分到三级），另有 100 个标签与 111 条关键词规则。
- 分类算法顺序：元数据主题/标签精确命中 → 关键词规则（书名权重高于主题/标签，高于简介）→ 分类节点名直接命中；无命中为「未分类」。标签合并文件名标签、元数据主题、命中规则标签、书名中出现的已知标签。
- 手动修改：详情页可改分类、状态、标签并锁定分类/状态（`category_locked` / `status_locked`）；重扫不会覆盖已锁字段。取消锁定后重扫或调用 PATCH 解锁会按规则重新分类/识别状态。
- 分类路径与标签在 `GET /api/taxonomy` 返回，分类筛选支持前缀（选「玄幻」包含「玄幻/东方玄幻」）。

### 可选 AI 分类（默认关闭）

- 默认 `ai.enabled=false`；即使配置了 API Key，未显式启用也不会调用。
- 在 Web UI「设置」或 `data/config.json` 的 `ai` 段配置 OpenAI 兼容接口：`base_url`、`api_key`、`model`、`enabled`、`send_intro`（默认 true）、`send_metadata`（默认 true）。环境变量 `PC_SERVICE_AI_ENABLED/BASE_URL/API_KEY/MODEL/SEND_INTRO/SEND_METADATA` 可覆盖。
- 扫描时仅在规则结果为「未分类」时调用 AI；扫描结束后 `POST /api/library/enrich`（`use_ai=true`）可对仍为回退分类的书批量补充分类；规则命中不请求。
- 无论 AI 是否配置，每本书最终都有分类：先结合目录名/文件名括号标签做规则匹配，仍未命中时归入 `其他`（不会保留「未分类」）。
- **不发送全文、正文、文件路径或封面**；只发送书名、作者、简介（默认开启，最多 1500 字符）和元数据（主题、标签、系列、出版社、语言、文件名标签、状态）。`send_intro=false` 可不发简介；`send_metadata=false` 不发元数据。
- 重复清理的 AI 歧义裁决同样只发送紧凑元数据（简介片段最多 300 字符），不发送全文或路径；`GET /api/health` 会返回监听地址、局域网 URL、回环地址警告与防火墙 TCP 端口提示。

## 存储容器与极致压缩

书库持久化是**单个可移植容器文件**：`<data-dir>/library.nrlib`（SQLite 单文件，`journal_mode=DELETE`，不用 WAL，因此不会残留 `-wal`/`-shm` 文件）。扫描完成后数据目录里通常只有这一个文件（另有可选的 `config.json`、`snapshots/`；扫描期间才短暂使用 `tmp/` 并清理）。

容器内：

- `books` / `folders` / `scans` / `transfer_tokens` / `archive_cache`：元数据索引、扫描报告、压缩包解压缓存、一次性 token 哈希（不存明文 token）。
- `blobs(text)`：内容寻址存储，主键是原始字节的 SHA-256；每本书的**原始文件完整内容**、封面图片、Calibre 转换出的 EPUB 都存在这里。相同 SHA-256 的内容只存一份（精确重复文件共享一个 blob）；不同格式的同书文本仍各有 blob，但书库去重关系会把它们归到同一组。
- 压缩策略：
  - **TXT、FB2**（UTF-8/文本类）用 **xz / LZMA2 preset 9 + EXTREME** 高压缩；若压缩后反而更大（极小文件）自动回退 `store`。
  - **EPUB、CBZ、ZIP、MOBI、AZW3、DOCX、PDF、转换后的 EPUB、封面图片等已压缩/二进制内容**用 `store` 原样存 BLOB，不做无效重压，保证可无损还原。
  - `blobs` 记录 `codec`、`raw_size`、`stored_size`；扫描报告的 `storage` 与 `GET /api/library/info` 返回块数、原始/实际大小、压缩比、节省百分比与各编码统计。
  - 压缩在扫描线程中进行：Web UI 的「扫描书库」走后台线程，不阻塞页面请求；`?sync=true` / CLI 时同步执行。
- 读取按需解压、流式传输：
  - 封面 `GET /api/books/{id}/cover` 从封面 blob 解压返回。
  - 发送到手机 `GET /api/transfer/{token}` 从内容 blob 流式读取；`store` 用 SQLite 增量 BLOB I/O 定位，`xz` 用增量解压到所需 Range，不把整本书载入内存。Range/长度/一次性 token 语义与原协议一致。
  - 转换与传输都不依赖用户源文件仍然存在（但扫描时不会修改或删除源文件）。
- 迁移与备份：
  - **直接拷贝**：停止服务后拷贝 `library.nrlib` 到另一台电脑或 USB；启动时加 `--library <路径>`（或替换新机器的 `<data-dir>/library.nrlib`）即可打开、查看、发送。源文件不需要一起拷。
  - **在线快照**：`POST /api/library/snapshot`（可传 `{"name":"xxx.nrlib"}`）或 `manage.py snapshot/export` 用 `VACUUM INTO` 生成一致的单个快照文件，输出到 `<data-dir>/snapshots/`，不中断服务。
  - **合并压缩**：`POST /api/library/compact` 或 `manage.py compact` 删除孤立 blob 并 `VACUUM`，回收删除/更新后的空闲页；可配合快照使用。
  - **导入**：`manage.py import --library <目标> --from <来源容器>`（默认拒绝覆盖，`--overwrite` 覆盖）；`manage.py info/verify` 查看统计与校验完整性。启动扫描与写入时不再产生外部书籍/封面/解压文件。
  - 删除 `.data/` 仍只重置服务数据，不影响用户源文件。

### 实测压缩收益（本仓库测试语料）

- 用仓库内 `README.md`、`CHANGELOG.md`、`PRIVACY.md` 与 `docs/*.md` 拼接的 117,446 字节中英混排中文文本做一次真实 xz 扫描：压缩为 40,568 字节（约 **2.9×**，节省 **65.5%**）；同批测试加入 EPUB、CBZ 后整体 122,418 → 45,540 字节（节省 **62.8%**），容器文件因 SQLite 页开销为 155,648 字节（单文件）。
- 测试夹具中高重复中文文本可到 40× 以上（仅用于验证压缩路径与流式解压，不代表真实小说）。真实网文/出版物的收益取决于文本冗余度，通常在 2–4× 量级，需以实际书库的 `GET /api/library/info` 为准；EPUB/CBZ/PDF 等已压缩格式不重压，收益接近 1×。

### 风险与取舍

- xz preset 9+EXTREME 偏重 CPU/内存，扫描大 TXT 时会较慢/占用较多内存；压缩在后台扫描线程执行，但一次仍会把整本待入库文件读入内存做压缩与 SQLite BLOB 写入。超大单文件（接近 1 GB）受 SQLite BLOB 与内存限制，建议拆分或后续改为分块容器。
- 单文件容器在 DELETE 日志模式下写入并发低于 WAL；扫描写库时会短暂锁库，接口读到的是最近一次提交。需要拷贝**正在运行**的容器时请用快照接口，或先停止服务直接复制（不要只拷主文件而漏掉事务中的改动）。
- 容器不做加密或访问口令；拷贝出去的文件包含压缩后的书籍内容与元数据。AI API Key 存在数据目录 `config.json`，不写进 `.nrlib`。
- 快照是完整容器拷贝，会占用与容器相当的额外磁盘空间；不保留历史版本，需要多版本时自行命名/归档快照。
- 迁移后传输 token 哈希随库复制；未过期的 token 在新机器上仍可能有效到原 TTL（一次性/5 分钟窗口），换机器后建议等待过期或不要分发旧 token。
- 旧版 `library.db` / `covers/` / `extracted/` / `converted/` 不会自动迁移（本模块尚未发布）；如本地开发曾生成旧 `.data`，请删除后重新扫描。

## 数据目录

默认 `pc_service/.data/`（可用 `--data-dir` 修改，已 gitignore）：

```text
.data/
  library.nrlib        单文件书库容器（元数据 + 内容/封面/转换 BLOB，无 WAL 残留）
  snapshots/           可选：API / manage.py 导出的 .nrlib 快照
  tmp/                 仅扫描/转换期间临时目录，结束后清理
  config.json          可选 AI 配置（Web UI 保存；不进容器）
```

`library.nrlib` 是迁移/备份的最小单位；`snapshots/` 可按需保留或拷走。

## Web UI

浏览器打开 `http://127.0.0.1:8765`：

- **书库**：分类树、状态/格式/重复筛选、标签、搜索（书名/作者/简介/标签）、网格/列表切换、分页、每本书封面/书名/作者/分类/字数/状态/格式/重复标记；点卡片看详情。
- **文件夹**：添加/移除本机文件夹，查看书籍数与上次扫描时间，单独或全部扫描；「入库并校验后删除源文件」开关（默认关闭，保存到 `config.json` 的 `scan` 段）。
- **快速扫描**：8+ 进程并行读取/哈希/提取元数据/生成封面/zstd 压缩，主进程批量写 SQLite；按内容 SHA-256 复用重复文件处理结果；保存扫描阶段、当前文件、百分比、速度与剩余时间，并在所有页面右下角显示。扫描启动时自动把遗留的 `running` 记录标为 `interrupted`，重扫会跳过已入库且未变更的书。每次扫描结束自动回填缺失封面与分类（已有书也补齐）。
- **扫描报告**：扫描进度（阶段、当前文件、进度条）、新增/更新/未变/重复/解压统计、跳过项（加密包、嵌套过深、解压失败等）、错误与元数据警告、归档明细。
- **重复管理**：按组列出重复关系与原因，标记保留版本。
- **详情**：编辑书名/作者/简介/标签/分类/状态并锁定；查看重复成员并切换保留版本；「转换为 EPUB」；「发送到手机」。
- **发送到手机**：生成 5 分钟一次性 token 与二维码，展示文件名、大小、SHA-256、倒计时、局域网地址、深链按钮与复制链接。
- **设置**：AI 分类开关与配置（默认关闭）；局域网/传输说明；「本地书库容器」统计卡片（容器路径、原始/实际大小、压缩比、节省百分比、编码分布、单文件状态）与「合并压缩」「导出快照」按钮。

## 发送到手机协议（App 端对接）

以下是服务端与 App 端必须保持一致的协议常量（实现见 `app/transfer.py`）。

### 常量

| 项 | 值 |
| --- | --- |
| Token 熵 | 128 bit（`secrets.token_urlsafe(16)`，22 个 URL-safe 字符） |
| Token 存储 | 数据库只存 SHA-256 哈希，不存明文；绑定 `book_id` |
| TTL | 默认 300 秒（5 分钟，`PC_SERVICE_TRANSFER_TTL_SECONDS`） |
| 一次性 | 是：首次成功下载请求原子消费；之后返回 410 `token_used` |
| 二维码内容 | `http://<PC局域网IP>:<端口>/t/<token>`（传输页 URL，不是文件直链） |
| 二维码生成 | 服务端离线 `qrcode` 生成 SVG（`GET /api/transfers/<token>/qr.svg`），不依赖外网/CDN |
| 传输页 | `GET /t/<token>`，展示书籍信息、倒计时、深链按钮「用夜读打开」与直接下载链接 |
| 文件下载 | `GET /api/transfer/<token>` |
| 扩展名白名单 | 默认 `epub`、`txt`、`cbz`（`PC_SERVICE_TRANSFER_EXTENSIONS`） |
| 大小上限 | 默认 2 GiB（`PC_SERVICE_TRANSFER_MAX_BYTES`） |
| 监听 | 默认 `0.0.0.0:8765`（局域网 + 本机） |
| 深链 scheme | `nightreader://receive` |

### 深链格式

```text
nightreader://receive?url=<encoded http://<PC>:<port>/api/transfer/<token>>&name=<encoded 书名>&author=<encoded 作者>&size=<字节数>&sha256=<下载文件 SHA-256 小写 hex>&intro=<encoded 简介>&wordCount=<字数整数>&status=<unknown|serializing|completed>&category=<分类路径>&tags=<逗号分隔标签>
```

- 参数顺序固定：`url, name, author, size, sha256, intro, wordCount, status, category, tags`。
- 所有值均以 UTF-8 百分号编码（空格编码为 `%20`，不用 `+`）。
- `url` 是单次下载 API 的完整地址；`name` 是书名（不是文件名；下载文件名见 `Content-Disposition`）；`size` 与 `sha256` 对应实际提供下载的文件（若经 Calibre 转换，则为转换后的 EPUB）；`tags` 为英文逗号连接；`status` 取值 `unknown` / `serializing` / `completed`。
- App 收到深链后：解析参数 → `GET url`（流式下载，校验 `size`/`sha256`）→ 导入本地书库并写入元数据。二维码只编码传输页地址，App 扫码后打开页面再点深链按钮，或由 App 直接解析页面中的深链。
- Android 17（API 37）以上首次接收时，App 会请求「附近设备」（区域网络）权限；拒绝或取消后需在系统设置中为夜读打开该权限再重新发送。区域网络以外的地址与 loopback 不请求权限。

### 接口细节

| 接口 | 说明 |
| --- | --- |
| `POST /api/books/{id}/transfer-token` | 生成一次性 token；若该书是可转换格式且已配置 Calibre，会先自动转换为 EPUB。返回 `token`、`transfer_page_url`、`api_url`、`qr_url`、`deep_link`、`filename`、`size`、`sha256`、`expires_at`（UTC ISO8601）、`ttl_seconds`、`base_url`、`book`。 |
| `GET /api/transfers/{token}/qr.svg` | 返回 `image/svg+xml` 二维码，内容为 `<base_url>/t/<token>`；过期/已用返回 410。 |
| `GET /t/{token}` | 手机传输页（不消费 token）；过期/已用返回 410。 |
| `GET /api/transfer/{token}` | 流式下载，支持单段 `Range`；成功后在开始推流前原子消费 token。 |

下载响应：

- 状态：完整请求 `200`；有效 `Range` 请求 `206`；无效/越界 `Range` 返回 `416`，带 `Content-Range: bytes */<size>` 且不消费 token；未知 token `404`；过期 `410 token_expired`；已用 `410 token_used`；扩展名不允许 `415 extension_not_allowed`；超过大小上限 `413 file_too_large`；不可上传 `409 not_uploadable`。
- 响应头：`Content-Length`、`Accept-Ranges: bytes`、`Range` 时带 `Content-Range: bytes <start>-<end>/<size>`、`Content-Disposition: attachment; filename="..."; filename*=UTF-8''...`（文件名已过滤路径、控制字符、Windows 非法字符与保留名）、`Cache-Control: no-store`、`X-Content-Type-Options: nosniff`；EPUB 为 `application/epub+zip`。
- `Range` 支持单段：`bytes=start-end`、`bytes=start-`、`bytes=-suffix`；多段 Range 返回 416。一次 token 只能发一个下载请求（包括 Range 请求）；若需断点续传，重新在 PC 端生成 token。打开 `/t/...` 或取 QR 不消费 token。
- 下载从 `.nrlib` 容器按需解压流式读取，不依赖源文件仍存在；源文件与容器内容都不会因传输被修改或删除。

### 其他 HTTP API 概览

- `GET /api/health`、`GET /api/taxonomy`、`GET /api/stats`
- `GET /api/folders`、`POST /api/folders` `{path}`、`DELETE /api/folders/{id}`
- `POST /api/scan`（可选 body `{"folder_ids":[...]}` 或 query `?sync=true` 同步等待返回报告）
- `GET /api/scans/current`、`GET /api/scans`、`GET /api/scans/{id}`
- `GET /api/books?q=&category=&status=&format=&duplicate=&tag=&page=&page_size=&sort=`
  - `duplicate=only`（所有重复组成员）、`duplicates`（仅非保留副本）、`unique`（无重复）
  - `category` 支持一级或完整路径前缀；`sort` 支持 `updated_at`、`added_at`、`title`、`author`、`word_count`、`file_size`、`category`、`status`
- `GET /api/books/{id}`、`PATCH /api/books/{id}`（`title`、`author`、`intro`、`category`、`status`、`tags`、`category_locked`、`status_locked`）、`GET /api/books/{id}/cover`
- `POST /api/books/{id}/convert`、`POST /api/books/{id}/set-primary`
- `GET /api/duplicates`、`POST /api/duplicates/recompute`
- `GET /api/settings/ai`、`PUT /api/settings/ai`
- `GET /api/library/info`（容器/压缩统计）、`POST /api/library/compact`、`POST /api/library/snapshot`
- CLI：`python manage.py info|verify|compact|snapshot|export|import --library <路径>`

## 测试

```powershell
cd pc_service
.\.venv\Scripts\python.exe -m pytest tests -q
```

覆盖：文本/CJK 统计与指纹、文件名解析、TXT（GBK 编码与侧车封面）、EPUB OPF/封面/描述/主题/状态、CBZ/ComicInfo、DOCX、FB2、MOBI EXTH、PDF、ZIP 中文文件名（GBK）与 zip slip、加密 ZIP/7Z、TAR、7Z、嵌套压缩包深度上限与数据库解压缓存、扫描去重（SHA-256/文本指纹/书名作者）、手动锁定与解锁重分类、Calibre 转换成功/失败、AI 禁用与请求内容（不含全文）、一次性 token 格式/过期/重放、Range/Content-Length/416（含 xz 压缩 blob 的流式 Range）、扩展名白名单、大小上限、文件名清洗、深链参数、二维码 SVG、传输页转义、真实 uvicorn 启动冒烟（含真实 HTTP 扫描与下载）、单文件容器验证（只留 `library.nrlib`、无 WAL/sidecar）、内容寻址去重与压缩策略/收益统计、封面与转换结果入库、仅拷贝单个容器到新目录后打开/封面/下载、快照/合并压缩/完整性校验、`manage.py` 导入导出 CLI、归档变化后旧成员清理与孤立 blob 回收。

CI 在 `.github/workflows/ci.yml` 新增 `pc-service` job（Python 3.12，Ubuntu），只跑 `pc_service/tests`，不影响 Flutter job。本地提交前也可只跑受影响测试。

### 手工验证步骤

1. 直接运行 `cd pc_service; .\start.ps1`，浏览器打开 `http://127.0.0.1:8765`。
2. 「文件夹」页添加一个含 TXT/EPUB/压缩包的测试文件夹 → 点「扫描书库」→ 在「扫描报告」确认进度与统计，检查 `skipped` 中的加密/嵌套过深项。
3. 「书库」页测试分类树、状态/格式/重复筛选、搜索、网格/列表切换、分页；点开一本书确认封面、简介、字数、分类、状态、标签与重复成员。
4. 在详情修改分类/状态并勾选锁定 → 对文件夹重扫 → 确认锁定值保留；取消锁定并保存/重扫可重新分类。
5. 「重复管理」确认保留版本与重复原因，试试「设为保留版本」。
6. 手机与电脑连同一 WiFi → 详情点「发送到手机」→ 用手机扫码打开传输页 → 点「用夜读打开」/下载链接 → 核对文件 SHA-256 与大小；再点一次确认 token 已失效（410）。
7. 在详情/列表测试 PDF/MOBI 状态：无 Calibre 时显示「需转换/不可上传」，点发送返回 409 并提示原因；安装 Calibre 或设置 `CALIBRE_EBOOK_CONVERT` 后可转换并发送。
8. 「设置」页确认 AI 默认关闭；开启后需填完整 base_url/model/api_key 才生效。
9. 查看「设置」页「本地书库容器」卡片：确认容器路径、原始/实际大小、压缩比、编码分布与「单文件：是」；点「合并压缩」「导出快照」后确认数据目录只多出快照文件，无 `-wal`/`-shm`/`-journal`。
10. 停服务，只拷贝 `library.nrlib` 到另一目录，用 `python run.py --library <拷贝路径> --data-dir <新数据目录>` 启动：书库列表、封面、搜索、发送到手机下载应与原库一致且内容 SHA-256 匹配。
11. 用 `python manage.py info/verify/snapshot/export/import --library ...` 验证快照导出、导入到新路径与完整性校验。

## 已知限制

- 无 OCR：图片型 PDF、扫描件、纯图片漫画不解文字；漫画字数记 0，封面取第一张图。
- PDF 仅做基础 Info 字典标题/作者解析与侧车元数据；不渲染 PDF 封面、不计 PDF 字数、不做 PDF 转文本。MOBI/AZW3 提取 EXTH 等元数据，不解析全文；MOBI 封面依赖侧车。
- RAR 依赖外部 UnRAR/7-Zip/bsdtar；未安装时跳过并在报告说明。7Z/ZIP/TAR 纯 Python 支持。
- 文本指纹对排版/章节标题差异敏感：同书不同格式若正文完全一致则命中；加了封面页、版权页、导航目录的 EPUB 可能只在更弱的书名+作者规则命中。TXT 编码识别偶发歧义时可手动修正元数据（分类/状态可锁定）。
- 漫画与仅元数据格式无可比对的文本指纹，主要靠书名+作者兜底。
- 转换需要本机安装 Calibre；转换仅输出 EPUB，其他目标格式不支持。
- 传输为单请求一次性 token；Range 与一次性同时使用时，一个 token 只能发一个 Range 请求，断点续传需重新生成。传输无断点重试、无加密（局域网 HTTP）；手机与 PC 需在可信局域网。
- Web UI 与 API 无登录鉴权，任何能访问该端口的局域网设备可查看/下载书库内容（下载仍需有效一次性 token）。仅在可信网络运行。
- 分类/状态标签基于规则与元数据；AI 分类默认关闭，开启后仅发送书名/作者/简介/元数据，不保证模型结果准确。
- 字数统计按 CJK 字符 + 非 CJK 字母数字串计词，不含标点；与某些平台「字数」口径可能不同。
- 单文件容器限制见「存储容器与极致压缩／风险与取舍」：xz 压缩耗 CPU/内存、单 BLOB 接近 1 GB 的边界、DELETE 日志写并发较低、拷贝运行中容器需用快照或停服务、容器不加密、旧版开发数据不自动迁移。数据目录默认在本机；不做云同步/多端同步；删除 `.data` 会重置（源文件安全）。
