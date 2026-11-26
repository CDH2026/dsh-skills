# SubmoduleSync · 同步并初始化子模块

| 项 | 值 |
|---|---|
| Tier | T1（完全可逆） |
| 关联维度 | D10 LFS/子模块 |
| requiresCapabilities | `not-bare` |
| 顺序 | 40 |

## 治什么病

`.gitmodules` 里的子模块 URL 改过但没 `sync`，`.git/config` 里还是旧地址，
`submodule update` 会去拉已经不存在的位置；未初始化的子模块则让构建直接失败。

## 判定依据（只读）

```
git submodule status --recursive
git config --file .gitmodules --get-regexp ^submodule\..*\.url$
git config --local --get-regexp ^submodule\..*\.url$
```

行首为 `-` → 未初始化；`+` → commit 与父仓库记录不一致；
另外比对 `.gitmodules` 与 `.git/config` 的 URL 是否一致。

## 执行

```
git submodule sync --recursive          # 仅当 URL 不一致时
git submodule update --init --recursive
```

**不用 `--remote`**：那会拉到远端最新，改变父仓库记录的 gitlink，属于越权修改。

## 补偿

```
git submodule update --checkout <path>
```

把各子模块回到 before 快照里记录的 gitlink sha。

## 边界

- 无 `.gitmodules` → 不适用
- 不修改用户工作区中的已跟踪文件