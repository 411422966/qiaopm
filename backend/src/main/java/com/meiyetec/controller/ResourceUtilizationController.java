package com.meiyetec.controller;

import com.meiyetec.annotation.SysOpLog;
import com.meiyetec.entity.ResourceUtilization;
import com.meiyetec.exception.BizCode;
import com.meiyetec.security.DataScopeService;
import com.meiyetec.service.ResourceUtilizationService;
import com.meiyetec.util.Result;
import lombok.RequiredArgsConstructor;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.format.annotation.DateTimeFormat;
import org.springframework.web.bind.annotation.*;

import java.time.LocalDate;
import java.time.format.DateTimeParseException;
import java.util.List;
import java.util.Map;

/**
 * M11 技师/房间利用率 — 按 PRD (2026-09-04 确认版) 计算
 * <p>技师利用率 = 实际服务时长 / 班表工作时长 × 100% (PRD 目标 > 75%)<br>
 * 房间占用率 = 已完成服务时长 / 营业时长 × 100% (PRD 目标 > 80%)
 */
@ConditionalOnProperty(name = "feature.legacy-missing-ddl.enabled", havingValue = "true", matchIfMissing = false)
@RestController
@RequestMapping("/resource/utilization")
@RequiredArgsConstructor
@SysOpLog(module = "ResourceUtilization")
public class ResourceUtilizationController {

    private final ResourceUtilizationService resourceUtilizationService;
    private final DataScopeService dataScopeService;

    /** 列表查询 */
    @GetMapping("/list")
    public Result<List<ResourceUtilization>> list(
            @RequestParam(required = false) Long storeId,
            @RequestParam(required = false) String resourceType,
            @RequestParam(required = false) Long resourceId,
            @RequestParam(required = false) @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate startDate,
            @RequestParam(required = false) @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate endDate) {
        return Result.success(resourceUtilizationService.queryList(storeId, resourceType, resourceId, startDate, endDate));
    }

    /** TOP 排行（按利用率 AVG 排序） */
    @GetMapping("/top")
    public Result<List<Map<String, Object>>> top(
            @RequestParam(required = false) Long storeId,
            @RequestParam(required = false) @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate startDate,
            @RequestParam(required = false) @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate endDate) {
        return Result.success(resourceUtilizationService.topUtilization(storeId, startDate, endDate));
    }

    /** 重算某日某门店利用率 */
    @PostMapping("/recalculate")
    public Result<Void> recalculate(@RequestBody Map<String, Object> params) {
        Object rawDate = params.get("date");
        if (rawDate == null || rawDate.toString().isEmpty()) {
            return Result.error(BizCode.BAD_REQUEST, "日期不能为空");
        }
        LocalDate date;
        try {
            date = LocalDate.parse(rawDate.toString());
        } catch (DateTimeParseException e) {
            return Result.error(BizCode.BAD_REQUEST, "日期格式应为 yyyy-MM-dd");
        }
        // 缺省不再静默取门店 1：按当前会话有效门店范围裁决（单店→本店，多店→400，越权→403）
        Long storeId = dataScopeService.resolveWritableStoreId(
                params.get("storeId") == null ? null : ((Number) params.get("storeId")).longValue());
        resourceUtilizationService.recalculate(storeId, date);
        return Result.success("重算完成", null);
    }
}
