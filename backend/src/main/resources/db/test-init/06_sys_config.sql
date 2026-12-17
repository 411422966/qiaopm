-- 06_sys_config.sql
-- 说明：sys_config 无 tenant_id 列，属全局配置（非租户级）。
-- 来源：业务库 meiyetec.sys_config。
-- 幂等：INSERT IGNORE + uk_sys_config_key 唯一键，可重复执行。

INSERT IGNORE INTO `sys_config`
    (`config_key`, `config_value`, `config_group`, `description`, `sort_order`)
VALUES
    ('log.retention-days',          '90', 'system', '日志保留天数（LogRetentionTask 使用，1-3650）', 10),
    ('idempotency.retention-hours', '24', 'system', '幂等键保留小时数',                              20);
