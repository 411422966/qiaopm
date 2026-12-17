# I215 — RefundAuditWorkflowService 五处生产缺陷（原第 6 项待确认项已结案为纯测试 bug）

> **状态**：**Partial（A/B/E 已修复；C/D/F 待业务/产品定夺；biz_employee 待确认项已结案）**
> **严重度**：**P1**（A/C/D 三项；B/E/F 为 P2/P3）
> **发现日期**：2026-12-05（I214 第 2 期迁移时暴露）
> **绑定基线**：HEAD `b1204ff`
> **来源**：I214 §9.4 第 1 / 4 / 5 项

## 缺陷 A：stats() 引用不存在的 pos_refund.deleted 列（P1）✅ 已修复（`9e65037`）

**现象**：退款审核看板的「SLA超时」指标恒为 0（SQL 报错被 jdbcCount 吞掉）。注：「今日通过/今日驳回」恒 0 的根因见缺陷 D（audit_time 全 NULL），与本缺陷无关。

**根因**：RefundAuditWorkflowService.java:552-560 的 SQL 带 `AND deleted=0`，但 pos_refund 表无 deleted 列（业务库/测试库均无，PosRefund 实体也无该字段）。jdbcCount 的 try/catch（:597-602）把 BadSqlGrammarException 吞掉返回 emptyMap，方法正常返回但指标缺失。

**影响**：生产环境 pos_refund 310 行，看板数字一直是假的，且调用方无法感知。

**修复建议**：删掉 `pos_refund` 查询里的两处 `AND deleted=0`（原建议行号 :556/:560 以修复前快照为准）；jdbcCount 的 catch 改为记录 WARN 日志。

**实际修复**：2026-12-05 commit `9e65037` 删除 `:553`、`:557-559` 两处 `AND deleted=0`。`jdbcCount` 的 `log.warn` 已存在，无需另加。

## 缺陷 B：pendingByPhase() 的 SLA 排序与 slaExceeded 边界判定相反（P2）✅ 已修复（`9e65037`）

**现象**：24~25 小时区间的单据「排在最前但没标超时」。

**根因**：RefundAuditWorkflowService.java:482 排序用 `apply_time < DATE_SUB(NOW(), INTERVAL 24 HOUR)`，:501 标记用 `hoursSinceApply > 24`。两者在 24.x 小时区间判定相反。

**修复建议**：排序改用 `TIMESTAMPDIFF(HOUR, apply_time, NOW()) > 24`，与标记同源。

**实际修复**：2026-12-05 commit `9e65037` 将 `slaExceeded` 改为时间戳比较 `applyTime.isBefore(LocalDateTime.now().minusHours(24))`，与 SQL 排序同源，避开 `Duration.toHours()` 向下取整。

## 缺陷 C：审核阈值双轨制——常量 500/5000 vs 表数据 5000/30000（P1）⬜ 待业务定夺

**现象**：800 元退款在业务库和测试库都会让 e2e_rejectAndResubmit 失败（期望 PENDING_STORE，实际 null）。

**根因**：两套阈值并存。
- RefundAuditWorkflowService.java:65-68 常量 500/5000 → auditByStore/auditByHq 判断 canTerminal
- pos_refund_audit_rule 表数据 5000/30000 → resolveInitialAuditStatus 判断是否需审核
- defaultRules()（:576-608）又用 500/5000/999999，第三处不一致

800 落在「常量 500 < 800 ≤ 表 5000」夹缝：resolveInitialAuditStatus 返回 null（自动通过），auditByStore 认为应走审核。

**影响**：生产 pos_refund 310 行 audit_status 全部 NULL，审核链从未被真实数据驱动。

**实测前提（2026-12-06 调查）**：生产 310 笔退款金额全部在 200~500 元之间（MIN=200，MAX=500），恰好全部落在表规则 L1（0~5000，auto_approve=1）的免审区 → `audit_status` 全 NULL 是**规则的正确结果**，不是「审核链坏了」。夹缝（500~5000 元）**存在但当前未触发**。

**修复建议**：需业务侧定夺（表为准 / 常量为准 / 分离关注点）。不修也要加类头注释说明双轨制意图。

## 缺陷 D：stats() 的 todayApprove / todayReject 恒为 0（P1）⬜ 待产品定口径

**现象**：stats() 返回的 `todayApprove` / `todayReject` 永远为 0，与日期无关。

**根因**：RefundAuditWorkflowService.java:554-555 的 SQL 用 `DATE(audit_time)=CURDATE()` 过滤，但 `pos_refund.audit_time` **310 行全为 NULL**（`audit_time` 只在 auditByStore/auditByHq/auditByFinance 里写入，而这 310 笔全部免审、从没走过审核动作）。`DATE(NULL)` → NULL → `CASE WHEN NULL` 不成立 → 恒 0。

**叠加矛盾**：`todayApprove` 用 `status='APPROVED'`（该列有 50 行 APPROVED），但这 50 行的 `audit_time` 也是 NULL → 即使有 APPROVED 单也统计不到。

**注**：`summary` 里的 `successCount`/`rejectedCount`/`cancelledCount`/`processingCount` 四个 status 值（SUCCESS/REJECTED/CANCELLED/PROCESSING）**全部是 RefundStatus 合法枚举值**，SQL 跑得通，`successCount` 返回真实值 260。**原缺陷 D 描述的「枚举没有 SUCCESS/PROCESSING」「successCount 恒为 0」已证伪。**

**修复建议**：「今日通过」的语义需产品/业务确认：
- 若指「退款审核通过」：改为统计 `audit_status='APPROVED' AND DATE(audit_time)=CURDATE()`
- 若指「退款完成」：改为统计 `status='SUCCESS' AND DATE(update_time)=CURDATE()`

## 缺陷 E：resolveInitialAuditStatus fallback 三档返回值全是 PENDING_STORE（P3）✅ 已修复（`12f17c6`）

**现象**：resolveInitialAuditStatus 在「租户无规则」的 fallback 分支里，三档金额（>5000 / >500 / >0）**全部返回 AUDIT_STATUS_PENDING_STORE**，但注释写「需 3 级 / 需 2 级 / 需 1 级」。

**根因**：RefundAuditWorkflowService.java:105-117 的 fallback 逻辑，注释与返回值不符。行为上没坏（`resolveInitialAuditStatus` 只返回起始相位，后续级别由 `resolveAuditLevel()` 单独算），但注释严重误导。

**实际影响**：低。生产 7 个租户都有规则，fallback 永不触发。

**修复建议**：统一注释与返回值（改注释为「无论金额都从 PENDING_STORE 起审」），或按注释意图让返回值差异化（但需先确认 `resolveAuditLevel()` 的调用契约）。

## 缺陷 F：THRESHOLD_HQ_MAX 在生产路径上完全未被使用（P2）⬜ 未修

**现象**：「≤ 5000 元总部终审」这条规则，在代码里没有实现在任何生产路径上。

**根因**：THRESHOLD_HQ_MAX（5000）常量只在 defaultRules() 里被引用（生产死代码）。auditByHq() 用的是 THRESHOLD_FINANCE_MIN（5000）判断是否需要财务，没用 THRESHOLD_HQ_MAX。也就是说「>500 进入总部 → ≤5000 总部终审 → >5000 转财务」这条链，中间「≤5000 总部终审」这一环**没有实现在代码里**。

**实际影响**：需业务确认「≤5000 总部终审」是否仍是有效规则。若已废弃，删掉 THRESHOLD_HQ_MAX + 更新 defaultRules；若仍生效，auditByHq 需要补上这一环。

**修复建议**：需业务先确认规则有效性。

## 待确认项：BookingCrossTenantStoreIsolationTest 引用 biz_employee 表不存在 ✅ 已结案（2026-12-06）

**结案结论**：**纯测试 bug，表名臆造**。

**证据**：
- 生产代码零引用（src/main/**、Mapper XML、db/sql 全部无 biz_employee）
- biz_employee 表在业务库/测试库/git 全历史中从未存在过
- biz_booking.employee_id 的 FK 明确指向 pos_employee.id

**修复**：commit `12f17c6` + 后续补丁
- `biz_employee` → `pos_employee`（5 处 SQL）
- 删 `biz_employee_schedule` INSERT 里不存在的 `store_id` 列
- 补 `pos_employee` INSERT 的 `deleted=0`
- 补 TenantContext 权限上下文（Set.of("*") + dataScope ALL）
- 解除 `@Disabled`

**验证**：`Tests run: 6, Failures: 0, Errors: 0` 全绿。

## 修复优先级

| 缺陷 | 优先级 | 状态 | 理由 |
|---|---|---|---|
| A（stats 静默降级） | P1 | ✅ 已修复 `9e65037` | 生产看板一直假，无报错 |
| B（SLA 边界相反） | P2 | ✅ 已修复 `9e65037` | 影响范围小但难察觉 |
| C（阈值双轨制） | P1 | ⬜ 待业务定夺 | 夹缝存在但当前未触发 |
| D（todayApprove/Reject 恒 0） | P1 | ⬜ 待产品定口径 | 看板两个核心指标一直是 0 |
| E（fallback 注释误导） | P3 | ✅ 已修复 `12f17c6` | 纯注释问题，生产不触发 |
| F（THRESHOLD_HQ_MAX 未使用） | P2 | ⬜ 待业务确认 | 规则可能未实现在代码里 |

## 调查背景（2026-12-06）

基于联合调查（RefundStatus 枚举、pos_refund status/audit_time 分布、pos_refund_audit_rule 表结构与数据、阈值常量使用点、defaultRules 调用点），修正了原 I215 中两处与实测矛盾的事实：
1. 原缺陷 D「枚举没有 SUCCESS/PROCESSING」已证伪——两者都是合法枚举值，successCount 返回真实值 260
2. 原缺陷 C「审核链从未生效」需补充前提——生产 310 笔金额全 ≤500，恰好全落在免审区

另发现 v2 迁移（500/5000 改造）从未在业务库执行（flyway_schema_history 仅 1 行，db/sql/* 非 Flyway 管理）。
