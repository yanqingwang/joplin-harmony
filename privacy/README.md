# Joplin 鸿蒙版隐私政策页面

静态页面，无 JavaScript、无外部资源，按 AppGallery 隐私政策链接规范（FAQ 50128）制作。

- `index.html`：中文版，用于国内区提交，URL 形如 `https://<域名>/privacy/`
- `en/index.html`：英文版，用于海外区提交，URL 形如 `https://<域名>/privacy/en/`

## AppGallery 提交要求

- 必须是静态 HTML 页面：中文显示、统一字体、UTF-8 编码、无需登录/点击/跳转，可被自动化分析；
- 不接受 PDF、Word、图片等文件格式，也不能托管在博客、微博、GitHub、云笔记等平台；
- 链接中的政策内容必须与 APP 内的隐私政策完全一致；
- 建议使用华为 AGC 云托管或自有 HTTPS 静态站点，提交时填写以 `/privacy/` 结尾的 URL。

## 提交前注意

- 应用内「设置 → 隐私政策」当前仍指向 `https://joplinapp.org/privacy/`（上游 Joplin 政策）。提交前需改为本页面的正式 URL，否则与链接内容不一致，可能审核不通过。
- 更新政策时，同步修改 `release/` 下的中英文 Markdown 与本站 HTML，并保持版本号、日期一致。