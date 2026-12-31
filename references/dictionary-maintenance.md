# 字典维护

## 文件

`assets/WB_DICT.csv`：两列 `chinese,english`，GBK + CRLF，UTF-8 BOM 也兼容读取。
可直接用 Excel 打开编辑；另存时选“CSV（逗号分隔）”并保持 GBK/ANSI 编码，避免 Excel 的 UTF-16。

- 表头固定为 `chinese,english`。
- 空行和两列格式的 `#` 注释行跳过；中文键经 NFKC 规范化、去掉所有空白后比较。
- 同一规范化中文的重复相同译法允许，采用首条；若存在不同译法则停止处理，需人工修正词典。
- 两列均须单行、非空、可编码为 GBK；英文不能含中文，中文键必须含中文。规范化后以 =、+、-、@ 开头的疑似公式词对不允许加入。

## 用 WorkBuddy 合并新表

`WBIMP` 生成的 `<图名>_WB_PAIRS.csv` 不会自动进字典。用户明确要求后执行：

```bash
python scripts/wb_job.py "<图名>_WB_PAIRS.csv" --dict-add          # 只预览
python scripts/wb_job.py "<图名>_WB_PAIRS.csv" --dict-add --apply  # 确认写入
```

- 已有中文且英文相同：跳过（same）。
- 已有中文但英文不同：不覆盖，只报告（conflict）。
- 新词：经去重后排序追加到字典末尾；不同译法对应同一新键时均不加入。非法词对会列入 invalid 跳过；列数或表头不符时整次合并终止。原有字典行保留原顺序。
- 写入前自动生成 `WB_DICT.csv.bak_<时间>` 备份；写后为 GBK+CRLF 无 BOM。

合并前核对 PAIRS 来源是否是本轮成功写入结果；若 CAD 撤销或输出表更新失败，不要使用相应候选表。已积累的项目字典在私人安装目录维护，不要覆盖公开发布包的默认字典。
