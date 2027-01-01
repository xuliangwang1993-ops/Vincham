# App Review Notes

This app records audio and, optionally, lets a computer on the same local network control it.

1. Microphone: used for recording and for live monitoring through the speaker. Plugging in headphones avoids feedback.
2. Speech recognition: on-device only (`requiresOnDeviceRecognition`). No audio is sent to Apple or any third party.
3. Local Network / MCP: an optional recorder-control endpoint for the user's own computer on the same LAN. It is **OFF by default**; the user must tap "启动服务" on the MCP screen. Requests require a Bearer token shown only on the device.
4. Remote audio is separately gated and **OFF by default**. Enabling it is the only path by which recorded audio leaves the device.
5. No account, no sign-in, no analytics, no advertising, no crash SDK.

All core features work without the network: record, pause, mark, listen, enhance, transcribe, export, share.

Privacy Policy: https://levo.technology/vincham/privacy.html
Support: https://levo.technology/vincham/support.html
