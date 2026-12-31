# 现场验收（简化版）

在 Windows + AutoCAD 2020 + 天正 T20 V6.0 的已保存脱敏 DWG 副本上测试。

| ID | 操作 | 通过条件 |
|---|---|---|
| CAD01 | APPLOAD | 命令仅 WBEXP、WBIMP 可用；旧命令提示未知命令 |
| CAD02 | WBEXP 框选中文图层 | 生成 `<图名>_WB_JOB.csv`，不改图；中文、handle、坐标正确 |
| CAD03 | `wb_job.py --todo` → 补译 `--pairs` → `--check` | 字典命中 source=table，AI 补译 source=ai；check 返回 0 |
| CAD04 | WBIMP | 英文显示在 WB-EN 层，位置字高旋转正确，带 XDATA；同目录生成 `<图名>_WB_PAIRS.csv`（两列 chinese,english，GBK） |
| CAD05 | 同范围再跑一次 WBIMP | 标注不重复；WB_PAIRS.csv 备份旧表后替换，本轮词对一致 |
| CAD06 | 人工 TEXT/LINE 及旧版无 XDATA 标签 | WBIMP/WBEXP 不删除、不统计这些实体 |
| CAD07 | 导出后改中文/图层或空英文再 WBIMP | 中止，无新删写 |
| CAD08 | 用 `wb_job.py <pairs> --dict-add --apply` | 仅显式执行才改 WB_DICT.csv；冲突不覆盖；有 .bak_ 备份；GBK+CRLF |
| CAD09 | 输出层锁定/冻结、文件被 Excel 占用 | 不自动解锁；按日志提示处理，不破坏原表 |

| CAD10 | 分别选 A、B 两组不同图层；A 标注成功后改 A 原文，仅翻译 B | 本轮 PAIRS 仅含 B 的新词对，不含 A 的历史标签 |
| CAD11 | 框选含 CT室、ICU病房 的图层；另含普通块及外部参照 | 中英混合文字可正常进入待译行；普通块参与扫描，外部参照不处理 |
| CAD12 | 同批同一中文给不同英文；另有重复同译法 | 冲突词不进入 PAIRS，重复同译法只保留一条 |
| CAD13 | 已有 PAIRS 后锁定 CSV 或模拟提交失败 | 日志明确更新失败；旧表保留或可从备份恢复，不能视为本轮输出 |
| CAD14 | WBIMP 后执行 U，不保存 DWG | CAD 修改应可撤销；CSV 不会随 U 回退，按说明弃用本轮候选文件 |

真实天正对象的 ActiveX 包围盒/XDATA/撤销行为需在 Windows 现场复测。
