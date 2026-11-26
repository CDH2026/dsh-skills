# LfsFetch · 拉取缺失的 LFS 对象

| 项 | 值 |
|---|---|
| Tier | T1 |
| reversible | **na**（纯增量下载，无需回滚） |
| 关联维度 | D10 LFS |
| requiresCapabilities | `lfs`, `not-bare` |
| 顺序 | 50 |

## 治什么病

LFS 指针在历史里、对象却不在本地。`git checkout` 得到的只是几 KB 的指针文本，
而不是真实文件内容——构建会以极其迷惑的方式失败。

## 判定依据（只读）

```
git lfs ls-files --all     # 仓库是否真的在用 LFS
git lfs fsck --pointers    # 缺失对象计数
```

`fsck` 失败（例如 lfs 未安装）时按"不适用"处理，避免误报。

## 执行

```
git lfs fetch --all
```

拉取所有 ref 引用的 LFS 对象。

## 补偿

`noop`。下载的对象留着无害；删掉反而可能影响其他仓库共享的 LFS 存储。
这是任务书 6.9 明确允许 `reversible=na` 的唯一组件。

## 边界

- 需要网络。离线环境返回 `ETIMEDOUT`，触发熔断分类而不是盲目重试
- 不修改任何本地状态（不删、不改写）