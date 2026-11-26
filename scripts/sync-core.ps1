# sync-core.ps1 - 同步决策核心（纯函数层：零 IO、零外部依赖、可独立单测）
#
# v0.5 (2026-10-17, P0-2): 从 asset-merge.ps1 抽出。决策与执行分离后，决策矩阵可用
# 夹具穷举验证，不必构造完整仓库 + 家目录 + baseline + 快照四件套。
#
# 契约：输入是三个哈希（$null = 该端不存在该资产），输出是四种决策之一。
#   SAME      两端一致，无需动作
#   UPLOAD    local 是变更方（collect 方向应上行）
#   DOWNLOAD  remote 是变更方（deploy 方向应下行）
#   CONFLICT  两端都变 / 一侧删除 —— 交给 policy 层决定"怎么呈现"，永不静默择一
#
# 产品级约束（不是策略开关）：删除永不自动传播。policy 只能决定冲突如何呈现
# （archive-and-halt / section-union / keep-both / device-local），不能决定删除是否生效。

function Get-AssetDecisionDetail($Base, $Local, $Remote) {
    if ($Local -eq $Remote) {
        if ($null -eq $Local) { return @{ decision = 'SAME'; reason = 'both-absent' } }
        return @{ decision = 'SAME'; reason = 'both-sides-equal' }
    }
    if ($null -eq $Base) {
        if ($null -eq $Local) { return @{ decision = 'DOWNLOAD'; reason = 'new-remote-only' } }
        if ($null -eq $Remote) { return @{ decision = 'UPLOAD'; reason = 'new-local-only' } }
        return @{ decision = 'CONFLICT'; reason = 'both-new-divergent' }
    }
    if ($null -eq $Local) { return @{ decision = 'CONFLICT'; reason = 'local-deleted-remote-present' } }
    if ($null -eq $Remote) { return @{ decision = 'CONFLICT'; reason = 'remote-deleted-local-present' } }
    if ($Local -eq $Base) { return @{ decision = 'DOWNLOAD'; reason = 'local-unchanged' } }
    if ($Remote -eq $Base) { return @{ decision = 'UPLOAD'; reason = 'remote-unchanged' } }
    return @{ decision = 'CONFLICT'; reason = 'both-changed' }
}

function Get-AssetDecision($Base, $Local, $Remote) {
    return (Get-AssetDecisionDetail $Base $Local $Remote).decision
}
