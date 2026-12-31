# Changelog

## v0.1.0 RC7
- 保持 WBEXP / WBIMP 两命令及现有安装形式不变。
- 修复仅用 --pairs 时跳过字典的漏洞，强化规范化去重、冲突处理、精确列数和公式样式检查。
- PAIRS 改为本轮完整成功写入的候选词对，排除冲突词，不再遍历历史标签，防止旧英文与新中文错配。
- JOB/PAIRS 同目录暂存和备份替换，失败留存可恢复文件；明确 CAD 撤销与 CSV 文件相互独立。
- 修复块外部参照布尔判断及中英混合文字自动跳过；旧 source=skip 保留待复核。
- 脱敏示例注释，更新安装、维护和现场验收说明，新增回归测试与 GitHub Actions。真实 AutoCAD/天正现场验收仍需执行。
- 默认字典 `assets/WB_DICT.csv` 更新为 50 条通用建筑/医疗术语：删除 `改造前`、`改造后`，新增 18 条结构/构造/门窗类常用词（梁、柱、楼板、基础、外墙、内墙、隔墙、防火墙、女儿墙、坡道、栏杆、吊顶、防水层、保温层、找平层、防火门、管道井、标高）。

## v0.1.0 RC6
- 大幅精简：AutoCAD 端只保留 `WBEXP`、`WBIMP` 两条命令；删除 `WBCHECK`、`WBGO`、`WBLIST` 及所有离线辅助命令。删除记忆/自动沉淀、检查模式、一键模式、清单 xlsx、私有记忆等脚本与资产。
- `WBIMP` 写入成功后自动保存 `<图名>_WB_PAIRS.csv` 新表（两列 `chinese,english`，GBK+CRLF，按中文排序）；新表不会自动合并进字典。
- `assets/WB_DICT.csv` 改为两列 `chinese,english`、GBK+CRLF、34 条常用术语（公开发布只保留少量常用词），Excel 直接人工维护；不再区分 word/suffix/rule/unit。
- `scripts/wb_job.py` 重写：`--todo` 按字典补全；`--pairs` 用补译结果填缺词；`--check` 只校验；`--dict-add --apply` 经用户要求把新表并入字典（冲突不覆盖，自动备份）。
- 删除 `wb_promote.py`、`wb_mem_seed.py`、`make_checklist.py`、`apply_checklist.py`、`ai_fill.py`、`first_run_check.py` 及 `WB_MEMORY.csv` / `WB_TERMS.csv`，依赖仅 Python 标准库。
- `WBTRANS.lsp` 从 115886 字节精简到约 84KB，保留扫描/写入/几何/XData 安全逻辑。

## v0.1.0 RC5
- 零终端跨图复用：`WBIMP` 写入成功后把词对合并到同目录 `WB_MEMORY.csv`，`WBEXP` 自动预填 `source=memory`（已在 RC6 删除）。

## v0.1.0 RC4
- `WBLIST` 对照表精简为两列；新增 `wb_promote.py`（已在 RC6 删除）。

## v0.1.0 RC3
- 精简为 5 条 CAD 命令并新增 `WBLIST`（RC6 进一步精简为 2 条）。

## v0.1.0 RC2
- 修复 `WBTRANS.lsp` 3 处字符串跨行；`check_lisp.py` 增加跨行字符串检查与回归测试。

## v0.1.0 RC1
- 初版发布，含三步法、词典与单文件安装包。
