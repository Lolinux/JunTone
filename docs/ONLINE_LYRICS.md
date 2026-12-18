# 在线歌词

在「设置 → 在线服务 → 在线歌词」开启搜索。内置 LRCLIB 使用预设地址。使用自建服务时选择「自定义服务」，填写 API 地址，点击「保存地址」。远程服务使用 HTTPS。本机回环服务支持 HTTP，例如 `http://localhost:8765`。

在歌曲的歌词面板打开「… → 搜索在线歌词…」，确认歌曲名和艺术家后点「搜索」。搜索时仅将这两个可编辑字段发送给当前服务。搜索结果不会自动关联，试听确认后可点「保存并使用」。恢复原版后，可以从歌词菜单导出已保存的 LRC。

## 自建服务接口

在填写的基础地址下提供与 LRCLIB 兼容的 `GET /api/search` 接口。例如填写 `https://lyrics.example.com` 时，钧天请求 `https://lyrics.example.com/api/search`。地址也可以带反向代理的路径前缀，或直接填以 `/api/search` 结尾的完整端点。

- 查询参数为 `track_name`，以及填了艺术家时的 `artist_name`。
- 返回 UTF-8 JSON 数组。每条记录包含数字 `id`、歌曲名 `trackName`（兼容 `name`），以及至少一项歌词 `syncedLyrics` 或 `plainLyrics`。可附 `artistName`、`albumName`、以秒计的 `duration` 和布尔型 `instrumental`。
- 匹配不到时返回 `200` 和空数组。用 `429` 或 `503` 返回限流和临时过载，可附 `Retry-After`。
- 客户端优先解析同步 LRC，失败或缺失时尝试纯文本。地址不携带账号、密码或令牌，服务端应直接返回结果。[LRCLIB API 文档](https://lrclib.net/docs#search-for-lyrics-records)
