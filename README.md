# mitv-helper

MiTV Helper：把 Mac 上的照片和视频经局域网送到小米电视 U 盘的 macOS 工具（拖一下即可，界面零术语），
并可浏览 / 取回 / 删除电视上的文件。纯 Swift 5.1 + AppKit，无第三方依赖，只需 Command Line Tools。

```bash
make            # cli + 单元测试 + app
make appbundle  # 打包 dist/MiTVHelper.app（装到 /Applications 即可）
```

## 文档

| 文档 | 内容 |
|---|---|
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | 架构、构建环境与约束、电视实测事实、模块与契约 |
| [`docs/PRODUCT_DESIGN.md`](docs/PRODUCT_DESIGN.md) | 产品定位、功能范围、界面与设计决策 |
| [`docs/ENGINE_NOTES.md`](docs/ENGINE_NOTES.md) | FTP 引擎实现笔记与错误映射 |
| [`docs/20261119_design_upload_target.md`](docs/20261119_design_upload_target.md) | 「存放位置」功能设计 |
| [`docs/KNOWN_ISSUES.md`](docs/KNOWN_ISSUES.md) | 遗留事项（只记未解决的，动手前先看） |
| [`docs/git-push-guide.md`](docs/git-push-guide.md) | 提交与推送规范 |

## 提交与推送（必读）

**两条硬规则**,任何一次提交和推送都必须满足,完整版见
[`docs/git-push-guide.md`](docs/git-push-guide.md):

1. **提交标题必须以「工具名 / 模型名」开头**

   ```bash
   git commit -m "mimocode/M31.1-flash feat: 一句话说清做了什么"
   ```

   格式:`<工具名>/<模型名> <类型>(<作用域>): <一句话摘要>`。前缀取值 `mimocode/M31.1-flash`
   (MiniMax Code / MiniMax-M3.1-Flash)、`zcode/GLM-5.4`、`deepseek/DeepSeek-Flash` 等,
   换工具或换模型就写当次实际用的那个。前缀必须在标题行**开头**。

2. **推送一律用 `fengyong` 账号,走 SSH**

   ```bash
   ssh -T git@github-fengyong                                      # 必须回 Hi fengyong!
   git push git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/<分支>
   ```

   这台机器的默认 SSH 身份,
   对本仓库**没有写权限**。`fengyong` 用的是独立密钥 + Host 别名 `github-fengyong`,
   推送必须走这个别名(2026-12-07 核对)。
   本机没有配置 git 的提交身份,提交时带上
   `-c user.name=fengyong -c user.email=fengyong@ustc.edu`。`gh` 已登录 `fengyong`。

这个仓库只有 `main` 一条线:**直接在 `main` 上提交并推送**,不切分支、不开 PR。
正因为没有 PR 兜底,提交之前 `make test && make typecheck` 必须全绿。
