# autocad-cn-en-labeler

版本：v0.1.0 RC7

AutoCAD / 天正图纸中文→英文标注工具。只保留一套最简单流程：

```
WBEXP 导出 <图名>_WB_JOB.csv
   ↓ 用户把 CSV 路径发给 WorkBuddy
WorkBuddy 按字典翻译，缺词由 WorkBuddy 补译
   ↓
WBIMP 写回英文，并保存本轮成功写入的 <图名>_WB_PAIRS.csv
```

## 安装

- GitHub ZIP：解压完整目录到新的 Skill 安装目录，例如 `~/.workbuddy/skills/autocad-cn-en-labeler`。
- 单文件 Markdown 安装包：按内嵌说明验证并解包；两种方式包含相同文件，任选其一。已有版本先备份并移走，尤其保留自定义字典。
- 在已保存的 DWG 副本中使用 APPLOAD 加载 `assets/WBTRANS.lsp`。CAD 端无需 Python；WorkBuddy 侧使用 Python 3.8+ 标准库。

## 字典

`assets/WB_DICT.csv` 是两列 `chinese,english` 的 GBK/CRLF 文本，Excel 直接打开即可人工增删改，现带 50 条常用建筑/医疗术语（少量常用词，可按需在 Excel 里增删）。字典只由 WorkBuddy 的 `scripts/wb_job.py` 读取，插件本身不需要词典即可导出。

## CAD 命令（仅 2 条）

| 命令 | 作用 |
|---|---|
| `WBEXP` | 框选文字所在图层，导出 `<图名>_WB_JOB.csv`（不改图） |
| `WBIMP` | 回写英文（`WB-EN` 层，带 XDATA），完整成功后自动保存本轮词对 `<图名>_WB_PAIRS.csv`（两列 `chinese,english`）；不自动存盘 |

## WorkBuddy 侧

```bash
python scripts/wb_job.py "<图名>_WB_JOB.csv" --todo          # 按字典填，列出仍缺的词
# 补译缺词为 pairs.json 后
python scripts/wb_job.py "<图名>_WB_JOB.csv" --pairs pairs.json
python scripts/wb_job.py "<图名>_WB_JOB.csv" --check          # 只校验；仍有未译返回 1

# 仅当用户要求把新表并入字典时
python scripts/wb_job.py "<图名>_WB_PAIRS.csv" --dict-add --apply
```

- `--pairs` 始终先按字典和规则补空缺，再使用 AI 译文；不覆盖已有译文。
- `--dict-add` 默认 dry-run；已存在的冲突词保留原值，新增的冲突词不加入，写入前自动 `.bak_` 备份。
- 新表只包含本轮完整成功写入的候选词对，不扫取旧标签。重复词合并，冲突词排除；旧表先备份再替换，失败时检查日志，勿使用旧表当作本轮结果。新表不会自动进入字典。
- 中文夹英文（如 CT室）不再自动跳过；旧版本留下的 `source=skip` 仍保留，升级后请复核。
- 图纸、工程 CSV、个性化字典不应上传 GitHub 或未经授权的服务。打开原始 JOB CSV 时请用 Excel 数据导入并指定各列为文本，不直接执行其中可能被识别为公式的原始文字。
- 编码：`WBTRANS.lsp` 纯 ASCII；`WB_JOB.csv` / `WB_PAIRS.csv` / `WB_DICT.csv` 为 GBK+CRLF。
- 英文统一写在 `WB-EN` 层（颜色 3）；仅清理带本工具 XDATA 且在本轮范围内旧标签；不自动解锁、不自动存盘；异常时用 `U` 撤销图纸修改；CAD 撤销不会撤销 CSV，请同时检查并弃用相应候选表。

## 开发与测试

```bash
python -m unittest discover -s tests -v
python scripts/check_lisp.py assets/WBTRANS.lsp
python scripts/build_standalone.py --skill . --out dist/autocad-cn-en-labeler.md
```

`scripts/build_standalone.py` 与 `scripts/install_standalone.py` 仍可用于单文件 md 分发，内容为白名单内的当前文件。

基础术语仍需专业人员核验。本工具不保证翻译准确率，也不自动保存图纸或自动修改字典。

本版本附带自动回归测试和 GitHub Actions 配置；真实 AutoCAD/天正加载、ActiveX 及撤销行为仍按 `docs/CAD_ACCEPTANCE.md` 现场验收，不能用 Python 静态检查替代。
