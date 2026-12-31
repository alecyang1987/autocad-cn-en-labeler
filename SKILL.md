---
name: autocad-cn-en-labeler
description: 在 Windows AutoCAD / 天正建筑中把图纸中文批量标注成英文。仅两条命令：WBEXP 导出待译 CSV，WorkBuddy 对照一份字典 WB_DICT.csv 翻译（有则按字典，无则补译），WBIMP 写回英文并保存本轮写入的中英对照新表。
---

# AutoCAD 图纸中英标注（简化版）

## 交付速查

- 插件：`assets/WBTRANS.lsp`（纯 ASCII，AutoCAD 中 APPLOAD 加载）
- 字典：`assets/WB_DICT.csv`（两列 `chinese,english`，GBK+CRLF，可直接用 Excel 编辑，现含 50 条常用词）
- 操作说明：`assets/user-guide-zh.txt`

## 固定流程

1. 用户在已保存的 DWG 副本中 `APPLOAD` 加载 WBTRANS.lsp，执行 `WBEXP`，框选要翻译的文字所在图层，得到 `<图名>_WB_JOB.csv`。
2. 用户把该 CSV 路径发给 WorkBuddy，WorkBuddy 执行：

```bash
python scripts/wb_job.py "<图名>_WB_JOB.csv" --todo
```

`--todo` 只读 `assets/WB_DICT.csv`（NFKC 规范化并去空白后精确匹配；另有少量面积/轴网规则和楼号后缀规则），命中就填 `english` 并标 `source=table`，未命中列在 `still open` 中。

3. 对未命中的词，WorkBuddy 在用户授权下补译，写成 JSON 对象（中文键、英文值）后执行：

```bash
python scripts/wb_job.py "<图名>_WB_JOB.csv" --pairs pairs.json
python scripts/wb_job.py "<图名>_WB_JOB.csv" --check
```

`--pairs` 先按字典和规则补空缺，再用 AI 补剩余空缺并标 `source=ai`，不覆盖已有译文；`--check` 只校验不改文件，返回 0 表示结构与范围内英文齐全。译文要求单行、无中文、可用 GBK 表示，且不得以可疑公式符号开头。

4. 用户回到 CAD 执行 `WBIMP`：先核对实时来源实体（handle/类型/中文/图层）及几何，异常即中止；写入英文到 `WB-EN` 层（带 XDATA），不自动存盘。写入成功（written>0 且 failed=0）时自动在同目录保存本轮成功写入的候选词对 **`<图名>_WB_PAIRS.csv`**（两列 `chinese,english`，GBK+CRLF，按中文排序）。不扫描历史标签，冲突词不导出；旧 CSV 先备份再替换。若保存失败，按日志恢复，勿把旧表当本轮新表。用户核对位置数量及候选词后自行 `Ctrl+S`，不满意 `U` 撤销；CAD 撤销不会撤销 CSV，需同步弃用该表。
5. 新表不自动加入字典。只有用户明确要求把新表并入字典时，WorkBuddy 才执行（先不带 `--apply` 预览，确认后加 `--apply`）：

```bash
python scripts/wb_job.py "<图名>_WB_PAIRS.csv" --dict-add --apply
```

已有相同译法跳过；规范化后与旧字典冲突保留原值，新词自身有冲突则均不加入；异常表头或列数终止，非法词对跳过。写前自动留 `.bak_` 备份。

## 规则

- CAD 命令只有 `WBEXP`、`WBIMP` 两条；旧命令（WBCHECK / WBGO / WBLIST 等）已删除。
- 字典 `assets/WB_DICT.csv` 表头固定为 `chinese,english`，两列；人工编辑保持 GBK（Excel 另存为 CSV ANSI/GBK）。`wb_job.py` 读取时兼容 GBK 与 UTF-8 BOM。
- 用户不让改的列（handle、中文、坐标、scope 等）不得修改。
- 不自动存盘；异常时不要保存，用 `U` 回退。不把真实工程 CSV 交给未获批准的服务。

- 中英混合文字（如 CT室）参与新导出；旧版本保留的 `source=skip` 需人工核对。不要将原始 JOB CSV 当可执行内容；在 Excel 中通过数据导入指定文本列。
- 发布前仅使用脱敏样例与默认字典，避免把工程词表、DWG、备份或密钥提交到 GitHub。
