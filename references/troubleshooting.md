# 常见问题

| 症状 | 检查 |
|---|---|
| 未知命令 WBEXP / WBIMP | APPLOAD 加载 `assets/WBTRANS.lsp`；确认是仅 2 条命令的简化版，文件保持纯 ASCII |
| WBEXP 没导出任何行 | 框选的是文字所在图层而非文字本身；该层无中文或只读对象无法读取时看命令行统计 |
| `wb_job.py --todo` 报 dictionary header | `assets/WB_DICT.csv` 表头必须是 `chinese,english` 两列；用 Excel 另存为 CSV（ANSI/GBK） |
| 词典中文变乱码 | 确认保存为 GBK；`wb_job.py` 兼容 UTF-8 BOM，但 CAD 侧表格统一 GBK |
| 有词没翻译 | `--todo` 的 `still open` 会列出来；由 WorkBuddy 补译后用 `--pairs` 填，再 `--check` |
| WBIMP 提示 Stale source identity / 缺几何 | 图纸文字、图层或类型已改；重新 WBEXP 并补译 |
| WBIMP 后没生成新表 | 只有 written>0 且 failed=0 才尝试生成 `<图名>_WB_PAIRS.csv`；检查命令行日志或关闭占用 CSV 的 Excel；更新失败应核对备份，不使用上次的旧表 |
| 新表出现在目录但不该进字典 | 这是设计如此；只有 WorkBuddy 显式运行 `--dict-add --apply` 才会改字典 |
| 输出层锁定/冻结 | 程序不会解锁；先处理图层再重试 |
| 旧英文残留 | 没有本工具 XDATA 的旧标签不会自动删除；请在副本上人工核对 |
| CSV 被 Excel 占用 | 关闭文件再重跑；wb_job.py 失败不会破坏原文件 |
| `--check` 返回 1 | 仍有范围内空译文或格式异常；按输出修复 |

工具不保证所有字体、自定义实体及 CAD 版本；先在已保存的 DWG 副本上验收。

- CT室、ICU病房 等原来被自动跳过的文字：升级后重新导出并检查历史 `source=skip`；对实际需翻译的行清空该 source 后再补译。
- 合并提示规范化词条冲突：手动检查两条译文，确认后重新预览；新增冲突词不会被自动选取。
- CAD 执行 U 不会撤销已生成的 CSV；弃用被撤销操作对应的候选词表。
