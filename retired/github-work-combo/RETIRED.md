# RETIRED — 失效技能归档

本技能已于 2026-11-24 归档失效，请勿使用。

## 失效原因

该技能教的是「HTTPS 读写组合」：读走 `github_*` 工具，写走 shell git 的 HTTPS 通道。
现在本机 git 已全面改为 **SSH 认证**（`git@github.com:` + ed25519 密钥），
HTTPS 通道的以下内容全部作废：

- `http.proxy` / `https.proxy` 配置 —— 已移除，SSH 不需要
- `http.<url>.sslcainfo` 证书排错 —— 已无 HTTPS 请求，无此问题
- `credential.helper` 与 token 注入 —— SSH 密钥免交互，不再需要
- `http.extraHeader` 推送技巧 —— 同上
- 镜像地址 `gh-proxy.org` —— 仅用于 HTTPS 读，SSH 直连更稳定

保留仍有效的部分：

- `github_*` 工具是只读的，无法替代 `git push`（这条判断依然正确）
- 两条通道配置互不共享（工具读环境变量，git 读自己的配置）

## 现役方案

见 `skills/dsh-ssh-git-setup/SKILL.md`。
