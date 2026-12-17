package com.meiyetec.controller;

import com.meiyetec.annotation.RequirePermission;
import com.meiyetec.annotation.SysOpLog;
import com.meiyetec.entity.CommissionTier;
import com.meiyetec.service.CommissionTierService;
import com.meiyetec.util.Result;
import lombok.RequiredArgsConstructor;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.web.bind.annotation.*;

import java.util.List;

// 提成相关表已就绪，独立于全局 legacy 开关启用
// @ConditionalOnProperty(name = "feature.legacy-missing-ddl.enabled", havingValue = "true", matchIfMissing = false)
@RestController
@RequestMapping("/commission/tier")
@RequiredArgsConstructor
@SysOpLog(module = "CommissionTier")
public class CommissionTierController {

    private final CommissionTierService commissionTierService;

    @GetMapping("/by-rule/{ruleId}")
    @RequirePermission("commission:rule:list")
    public Result<List<CommissionTier>> getByRuleId(@PathVariable Long ruleId) {
        return Result.success(commissionTierService.getTiersByRuleId(ruleId));
    }

    @PostMapping("/batch/{ruleId}")
    @RequirePermission("commission:rule:edit")
    public Result<Void> batchSave(@PathVariable Long ruleId, @RequestBody List<CommissionTier> tiers) {
        commissionTierService.batchSaveTiers(ruleId, tiers);
        return Result.success("保存成功", null);
    }

    @DeleteMapping("/{id:\\d+}")
    @RequirePermission("commission:rule:delete")
    public Result<Void> delete(@PathVariable Long id) {
        commissionTierService.removeById(id);
        return Result.success("删除成功", null);
    }
}
