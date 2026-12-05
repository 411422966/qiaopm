# I215 — RefundAuditWorkflowService 四处生产缺陷

> **状态**：**Partial（A1+A2 已修复 2026-12-05 commit `9e65037`；A3 待业务定夺；缺陷 D 已登记未修）**
> **严重度**：**P1**
> **发现日期**：2026-12-05（I214 第 2 期迁移时暴露）
> **绑定基线**：HEAD `b1204ff`
> **来源**：I214 §9.4 第 1 / 4 / 5 项

## 缺陷 A：stats() 引用不存在的 pos_refund.deleted 列（P1）✅ 已修复（`9e65037`）

**现象**：退款审核看板「今日申请/今日通过/今日驳回/SLA超时」4 个指标恒为 0，不抛异常。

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

**修复建议**：需业务侧定夺（表为准 / 常量为准 / 分离关注点）。不修也要加类头注释说明双轨制意图。

## 缺陷 D：stats() 的 summary 使用不存在的 status 值（P2）⬜ 未修

**现象**：stats() 返回的 `successCount` / `processingCount` 恒为 0。

**根因**：RefundAuditWorkflowService.java:539-546 的 summary 查询用 `status='SUCCESS'` / `status='PROCESSING'`，但 `pos_refund.status` 实际取值域来自 `RefundStatus` 枚举（DRAFT / AUDIT / APPROVED / REJECTED / CANCELLED 等），没有 `SUCCESS` 和 `PROCESSING`。

**叠加矛盾**：同一方法里 `todayApprove` 用 `status='APPROVED'`（正确），但 `summary.successCount` 用 `status='SUCCESS'`（错误）—— 两处口径互相矛盾。

**影响**：退款看板的「成功数 / 处理中数」两个数字永远是 0。

**修复建议**：需先确认 `pos_refund.status` 的实际取值域（查 `RefundStatus` 枚举 + 业务库 `SELECT DISTINCT status FROM pos_refund`），再把 summary 的 `SUCCESS` / `PROCESSING` 改为正确值（大概率是 `APPROVED` / `AUDIT`）。

## 待确认项：BookingCrossTenantStoreIsolationTest 引用 biz_employee 表不存在

**现象**：测试 INSERT INTO biz_employee，但该表业务库/测试库都不存在；biz_booking.employee_id 的 FK 实际指向 pos_employee。

**待确认**：生产代码是否也引用 biz_employee。只有测试引用 → 测试 bug 改表名；生产也引用 → 单独立 issue。

## 修复优先级

| 缺陷 | 优先级 | 状态 | 理由 |
|---|---|---|---|
| A（stats 静默降级） | P1 | ✅ 已修复 `9e65037` | 生产看板一直假，无报错 |
| B（SLA 边界相反） | P2 | ✅ 已修复 `9e65037` | 影响范围小但难察觉 |
| C（阈值双轨制） | P1 | ⬜ 待业务定夺 | 审核链从未生效，涉及资金流 |
| D（summary status 口径） | P2 | ⬜ 未修 | 同型静默 bug，需先查 RefundStatus 枚举 |
| 待确认项（biz_employee） | P2 | ⬜ 待确认 | 确认后再定 |
