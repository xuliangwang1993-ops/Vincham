# Vincham Port 主页面（Flutter）

分支：feat/port-main-page。线上地址：https://omb.x-connect.ai/port-app/ （悉尼 Vultr 45.76.120.208，HTTP Basic 登录）。
打开 /port-app/ 会直接落在 Port 标签页。

## 页面结构

1. 顶部麦克风栏
   - 数据来自 Gate Hub 的 GET /api/mic（候选 = 已登记、已连接、支持麦克风的应用）和 GET /api/apps（取页面地址）。每 4 秒轮询一次。
   - 断开或注销的应用会从栏里消失；当前持有者高亮。
   - 短按：POST /api/mic/assign，把登记表里的麦克风持有者改成该应用。
   - 长按：在新标签页打开该应用在登记表里的 url。
   - “语音切换”：网页端用浏览器 Web Speech API 识别一句话（Chrome/Edge/Safari，需要麦克风权限），把文字交给 POST /api/voice/resolve（支持“把麦给 X”“give mic to X”）。识别不可用时弹出输入框，可手动输入指令文本。
   - “收回麦克风”：POST /api/mic/reclaim。输入“收回麦克风”也会走这个接口。
2. 中部已连接服务：GET /api/apps。显示在线/离线/连接失败、类型、是否支持麦克风、最近心跳时间；有 last_error 或非 connected 状态的会标红并显示错误。
   注意：Gate Hub 的 last_heartbeat 是连接/重连探测成功的时间，不是单独的“二次验证时间”，所以页面上写的是“最近心跳”。
3. 底部：搜索框 + 默认折叠的“可连接的服务”（GET /api/catalog，只列未连接的，按分类分组；输入搜索词会自动展开）。最下方是默认折叠的“自定义连接”。
   点击服务会确认后调用 POST /api/connect：这是 Gate Hub 的登记 + 可达性探测，不是第三方 OAuth 授权，确认框里已如实说明。

## 麦克风占用检测的平台差异

- MicOccupancyProvider 抽象：
  - HubMicOccupancyProvider：网页、iOS、Android 使用。只反映 Gate Hub 登记表，看不到其他应用真实的麦克风使用情况（浏览器和 iOS 都不允许）。
  - WindowsMicOccupancyProvider：在 Hub 数据之上合并 Windows 注册表
    HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone（含 NonPackaged）。
    LastUsedTimeStart != 0 且 LastUsedTimeStop == 0 视为正在使用；最近 10 分钟内停止使用的也显示；更早的历史记录视为已关闭并隐藏。
    解析函数 parseRegQueryOutput 有单元测试，但尚未在真实 Windows 机器上运行过。
- “交麦”在所有平台都只是更新 Gate Hub 登记表，不能强制切换其他应用的录音。
- 本仓库 apps/mobile 目前没有 windows/ 目录，需要先在 Windows 上执行 flutter create --platforms=windows . 才能出 Windows 包；Linux 上无法编译 Windows exe。
- iOS/Android 原生端长按打开链接目前没有接入 url_launcher，会提示无法打开；网页和桌面端可以打开。原生端访问 /port-app/hub/ 还需要 Basic 登录凭据，目前面向网页使用。
- iOS 构建仍走仓库根目录 codemagic.yaml（soundtitle-ios），本次没有改动它。

## 服务端部署（Vultr）

- 静态文件：/var/www/port-app/（flutter build web --release --base-href /port-app/ --no-web-resources-cdn）
- 代理：/opt/port-app-proxy/port_app_proxy.py，systemd port-app-proxy.service，只监听 127.0.0.1:8856。
  - 从 /etc/gate-hub.env 读取 GATE_HUB_TOKEN 并在服务端加上 Authorization，浏览器拿不到这个令牌。
  - 只转发白名单：GET /api/mic、GET /api/apps、GET /api/catalog、POST /api/mic/assign、POST /api/mic/reclaim、POST /api/voice/resolve、POST /api/connect。
  - 还要求 nginx 注入的 X-Port-App-Access 与 /etc/port-app-proxy.env 中的 PORT_APP_PROXY_SECRET 一致。
- nginx（/etc/nginx/sites-enabled/omb-public）：新增 /port-app、/port-app/、/port-app/hub/，三者都要求 Basic 登录（/etc/nginx/port-app.htpasswd）。
  /port-app/ 里补了 application/wasm 的 MIME 类型（系统 mime.types 没有 wasm）。
- 登录账号密码保存在服务器 /root/port-app-access.txt（权限 600）。
- 没有改动 /opt/gate-hub、/opt/gate-mcp、/opt/vincham-port 及 nginx 的 /gatehub/、/gatemcp/、/port/。

## 构建与测试

    cd apps/mobile
    flutter pub get
    flutter analyze
    flutter test
    flutter build web --release --base-href /port-app/ --no-web-resources-cdn

需要 Dart SDK >= 3.14.4（Flutter 3.50.4）。
