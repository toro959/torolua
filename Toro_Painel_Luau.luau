--[[
    BloxStrike ESP + Aimbot
    Motor: Roblox (2026)
    Team check: Player.Team object comparison — mais robusto que TeamColor,
                resiste a remapeamentos de cor e times com cores idênticas acidentais.
    Offsets: nenhum — usa a API Roblox diretamente via LocalScript.
    Build: executar via executor (Synapse X, KRNL, Xeno, Delta, Solara, etc.)
]]

-- ============================================================
-- CONFIGURAÇÃO — ajuste sem mexer na lógica
-- ============================================================
local CFG = {
    -- ESP
    esp_enabled      = true,
    esp_boxes        = true,       -- caixas 2D ao redor do personagem
    esp_names        = true,       -- nome do jogador
    esp_distance     = true,       -- distância em studs
    esp_health       = true,       -- barra de vida
    esp_max_distance = 500,        -- studs — ignora alvos além disso
    color_enemy      = Color3.fromRGB(255, 60,  60),
    color_name       = Color3.fromRGB(255, 255, 255),
    color_distance   = Color3.fromRGB(180, 180, 180),
    color_health_hi  = Color3.fromRGB(0,   220, 0),
    color_health_lo  = Color3.fromRGB(220, 0,   0),
    color_box_fill   = Color3.fromRGB(255, 60,  60),
    box_fill_alpha   = 0.08,       -- 0 = transparente, 1 = sólido

    -- Aim
    aim_enabled      = true,
    aim_key          = Enum.UserInputService.MouseButton2, -- botão direito do mouse
    aim_fov          = 120,        -- raio em pixels da tela
    aim_smoothing    = 0.18,       -- 0 = snap instantâneo, 1 = muito suave
    aim_bone         = "Head",     -- "Head" ou "HumanoidRootPart"
    aim_check_los    = true,       -- só mira em alvos com linha de visão livre

    -- Geral
    show_fov_circle  = true,       -- desenha o círculo de FOV na tela
    color_fov_circle = Color3.fromRGB(255, 255, 255),
}

-- ============================================================
-- SERVIÇOS E REFERÊNCIAS
-- ============================================================
local Players        = game:GetService("Players")
local RunService     = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace      = game:GetService("Workspace")

local LocalPlayer    = Players.LocalPlayer
local Camera         = Workspace.CurrentCamera

-- ============================================================
-- LAYER DE DESENHO
-- ============================================================
local DrawingLayer = Instance.new("ScreenGui")
DrawingLayer.Name          = "BSLayer"
DrawingLayer.ResetOnSpawn  = false
DrawingLayer.IgnoreGuiInset = true

-- Espera o PlayerGui existir antes de parental
local function getPlayerGui()
    return LocalPlayer:FindFirstChildOfClass("PlayerGui")
        or LocalPlayer:WaitForChild("PlayerGui", 10)
end

DrawingLayer.Parent = getPlayerGui()

-- Pool de frames reutilizáveis para evitar criação/destruição a cada frame
local framePool = {}
local function acquireFrame()
    if #framePool > 0 then
        local f = table.remove(framePool)
        f.Visible = true
        return f
    end
    local f = Instance.new("Frame")
    f.BackgroundTransparency = 1
    f.BorderSizePixel        = 0
    f.Parent                 = DrawingLayer
    return f
end

local function acquireLabel()
    -- reutiliza labels guardados em pool separado
    if framePool._labels and #framePool._labels > 0 then
        local l = table.remove(framePool._labels)
        l.Visible = true
        return l
    end
    local l = Instance.new("TextLabel")
    l.BackgroundTransparency = 1
    l.TextStrokeTransparency = 0.5
    l.TextStrokeColor3       = Color3.new(0,0,0)
    l.Font                   = Enum.Font.GothamBold
    l.TextSize               = 11
    l.Parent                 = DrawingLayer
    return l
end

local activeDrawings = {}

local function releaseAll()
    for _, obj in ipairs(activeDrawings) do
        obj.Visible = false
        if obj:IsA("TextLabel") then
            framePool._labels = framePool._labels or {}
            table.insert(framePool._labels, obj)
        else
            table.insert(framePool, obj)
        end
    end
    table.clear(activeDrawings)
end

-- ============================================================
-- FUNÇÕES PURAS DE MATEMÁTICA E PROJEÇÃO
-- ============================================================

-- Converte posição 3D para posição 2D na tela.
-- Retorna (Vector2, profundidade, visível).
local function worldToScreen(pos3d)
    local screenPos, inBounds = Camera:WorldToViewportPoint(pos3d)
    return Vector2.new(screenPos.X, screenPos.Y), screenPos.Z, inBounds and screenPos.Z > 0
end

-- Projeta os 8 cantos da bounding box do personagem e retorna o retângulo 2D.
-- Retorna (topLeft: Vector2, size: Vector2, ok: bool)
local function characterBoundingBox(character)
    local root = character:FindFirstChild("HumanoidRootPart")
    if not root then return nil, nil, false end

    -- Extents em studs ao redor do HRP
    local halfW, halfH = 1.5, 3.0
    local center = root.Position

    local corners3d = {
        center + Vector3.new( halfW,  halfH,  halfW),
        center + Vector3.new(-halfW,  halfH,  halfW),
        center + Vector3.new( halfW,  halfH, -halfW),
        center + Vector3.new(-halfW,  halfH, -halfW),
        center + Vector3.new( halfW, -halfH,  halfW),
        center + Vector3.new(-halfW, -halfH,  halfW),
        center + Vector3.new( halfW, -halfH, -halfW),
        center + Vector3.new(-halfW, -halfH, -halfW),
    }

    local minX, minY =  math.huge,  math.huge
    local maxX, maxY = -math.huge, -math.huge
    local anyVisible = false

    for _, c in ipairs(corners3d) do
        local s, _, vis = worldToScreen(c)
        if vis then
            anyVisible = true
            if s.X < minX then minX = s.X end
            if s.Y < minY then minY = s.Y end
            if s.X > maxX then maxX = s.X end
            if s.Y > maxY then maxY = s.Y end
        end
    end

    if not anyVisible then return nil, nil, false end
    return Vector2.new(minX, minY), Vector2.new(maxX - minX, maxY - minY), true
end

-- Interpola cor entre vermelho e verde com base em fração [0,1].
local function healthColor(fraction)
    fraction = math.clamp(fraction, 0, 1)
    return Color3.new(
        CFG.color_health_lo.R + (CFG.color_health_hi.R - CFG.color_health_lo.R) * fraction,
        CFG.color_health_lo.G + (CFG.color_health_hi.G - CFG.color_health_lo.G) * fraction,
        CFG.color_health_lo.B + (CFG.color_health_hi.B - CFG.color_health_lo.B) * fraction
    )
end

-- Distância euclidiana 3D entre dois Vector3.
local function dist3d(a, b)
    return (a - b).Magnitude
end

-- ============================================================
-- TEAM CHECK — específico para BloxStrike
-- ============================================================
-- BloxStrike usa o serviço Teams padrão do Roblox com dois times
-- cujos nomes variam por locale mas o objeto Player.Team é único e confiável.
-- A comparação de objeto (==) é o método mais robusto:
--   - Não falha se o jogo usar a mesma cor para dois times distintos.
--   - Não falha se o servidor mudar TeamColor em runtime (não comum, mas possível).
--   - Player.Neutral == true significa espectador/sem time — tratado como inimigo
--     para não suprimir ESP em estados de transição (respawn, etc.).

local function isSameTeam(targetPlayer)
    -- Sem time local definido: assume que qualquer um é inimigo para não suprimir ESP.
    if LocalPlayer.Neutral or LocalPlayer.Team == nil then
        return false
    end
    -- Sem time do alvo: espectador ou em transição, não é aliado.
    if targetPlayer.Neutral or targetPlayer.Team == nil then
        return false
    end
    -- Comparação por objeto — a verificação mais confiável no ecossistema Roblox.
    return LocalPlayer.Team == targetPlayer.Team
end

-- ============================================================
-- LINHA DE VISÃO (LoS)
-- ============================================================
local RAY_PARAMS = RaycastParams.new()
RAY_PARAMS.FilterType = Enum.RaycastFilterType.Exclude

local function hasLineOfSight(fromPos, toPos, characterToExclude)
    RAY_PARAMS.FilterDescendantsInstances = {
        LocalPlayer.Character or {},
        characterToExclude,
    }
    local direction = toPos - fromPos
    local result    = Workspace:Raycast(fromPos, direction, RAY_PARAMS)
    -- Se o raycast não bateu em nada (ou bateu no próprio alvo), há LoS.
    return result == nil
end

-- ============================================================
-- COLETA DE ALVOS VÁLIDOS
-- ============================================================
local function getTargets()
    local targets = {}
    local localChar = LocalPlayer.Character
    local localRoot = localChar and localChar:FindFirstChild("HumanoidRootPart")

    for _, player in ipairs(Players:GetPlayers()) do
        if player == LocalPlayer then continue end
        if isSameTeam(player) then continue end

        local char = player.Character
        if not char then continue end

        local hum  = char:FindFirstChildOfClass("Humanoid")
        local root = char:FindFirstChild("HumanoidRootPart")
        if not hum or not root then continue end
        if hum.Health <= 0 then continue end

        local distance = localRoot and dist3d(localRoot.Position, root.Position) or math.huge
        if distance > CFG.esp_max_distance then continue end

        table.insert(targets, {
            player   = player,
            char     = char,
            hum      = hum,
            root     = root,
            distance = distance,
            hp       = hum.Health,
            maxHp    = hum.MaxHealth,
        })
    end

    return targets
end

-- ============================================================
-- DESENHO DE ESP
-- ============================================================
local function drawBox(topLeft, size, color, fillAlpha)
    -- Borda externa
    local border = acquireFrame()
    border.Position         = UDim2.fromOffset(topLeft.X - 1, topLeft.Y - 1)
    border.Size             = UDim2.fromOffset(size.X + 2, size.Y + 2)
    border.BackgroundColor3 = color
    border.BackgroundTransparency = 0.3
    table.insert(activeDrawings, border)

    -- Preenchimento
    local fill = acquireFrame()
    fill.Position         = UDim2.fromOffset(topLeft.X, topLeft.Y)
    fill.Size             = UDim2.fromOffset(size.X, size.Y)
    fill.BackgroundColor3 = CFG.color_box_fill
    fill.BackgroundTransparency = 1 - fillAlpha
    table.insert(activeDrawings, fill)
end

local function drawLabel(text, pos, color, anchorX, anchorY)
    local label = acquireLabel()
    label.Text              = text
    label.TextColor3        = color
    label.Position          = UDim2.fromOffset(pos.X, pos.Y)
    label.AnchorPoint       = Vector2.new(anchorX or 0.5, anchorY or 0)
    label.Size              = UDim2.new(0, 200, 0, 14)
    table.insert(activeDrawings, label)
end

local function drawHealthBar(topLeft, size, fraction)
    local barW    = 3
    local margin  = 3
    local barX    = topLeft.X - barW - margin
    local barH    = size.Y

    -- Fundo (preto)
    local bg = acquireFrame()
    bg.Position         = UDim2.fromOffset(barX, topLeft.Y)
    bg.Size             = UDim2.fromOffset(barW, barH)
    bg.BackgroundColor3 = Color3.new(0, 0, 0)
    bg.BackgroundTransparency = 0.3
    table.insert(activeDrawings, bg)

    -- Preenchimento colorido
    local hpH = math.ceil(barH * fraction)
    local fg  = acquireFrame()
    fg.Position         = UDim2.fromOffset(barX, topLeft.Y + (barH - hpH))
    fg.Size             = UDim2.fromOffset(barW, hpH)
    fg.BackgroundColor3 = healthColor(fraction)
    fg.BackgroundTransparency = 0
    table.insert(activeDrawings, fg)
end

-- ============================================================
-- CÍRCULO DE FOV
-- ============================================================
local fovCircle do
    -- Implementado como um UICorner num frame quadrado centralizado
    local container = Instance.new("Frame")
    container.Name                = "FovCircle"
    container.AnchorPoint         = Vector2.new(0.5, 0.5)
    container.BackgroundColor3    = CFG.color_fov_circle
    container.BackgroundTransparency = 1
    container.BorderSizePixel     = 1
    container.BorderColor3        = CFG.color_fov_circle
    container.Parent              = DrawingLayer

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(1, 0)
    corner.Parent       = container

    fovCircle = container

    local function updateFovCircle()
        local vp     = Camera.ViewportSize
        local center = vp / 2
        local d      = CFG.aim_fov * 2
        fovCircle.Position = UDim2.fromOffset(center.X - CFG.aim_fov, center.Y - CFG.aim_fov)
        fovCircle.Size     = UDim2.fromOffset(d, d)
        fovCircle.Visible  = CFG.show_fov_circle and CFG.aim_enabled
    end
    updateFovCircle()
    Camera:GetPropertyChangedSignal("ViewportSize"):Connect(updateFovCircle)
end

-- ============================================================
-- AIMBOT — seleção de alvo e suavização
-- ============================================================

-- Distância angular do centro da tela ao ponto projetado (em pixels).
local function screenDistFromCenter(screenPos2d)
    local vp     = Camera.ViewportSize
    local center = vp / 2
    return (screenPos2d - center).Magnitude
end

-- Seleciona o melhor alvo dentro do FOV e com LoS (opcional).
local function selectAimTarget(targets)
    local best      = nil
    local bestDist  = CFG.aim_fov -- só candidatos dentro do FOV

    for _, t in ipairs(targets) do
        local bone = t.char:FindFirstChild(CFG.aim_bone)
            or t.char:FindFirstChild("HumanoidRootPart")
        if not bone then continue end

        local screenPos, _, visible = worldToScreen(bone.Position)
        if not visible then continue end

        local d = screenDistFromCenter(screenPos)
        if d >= bestDist then continue end

        if CFG.aim_check_los then
            local camPos = Camera.CFrame.Position
            if not hasLineOfSight(camPos, bone.Position, t.char) then continue end
        end

        bestDist = d
        best     = { target = t, bone = bone, screenPos = screenPos }
    end

    return best
end

-- Aplica suavização e move a câmera em direção ao alvo.
-- Usa CFrame interpolation para suavidade; não usa mouse.Delta (evita conflito com o jogo).
local function applyAim(bonePosition, dt)
    local currentCF = Camera.CFrame
    local targetCF  = CFrame.lookAt(currentCF.Position, bonePosition)
    -- Fator de interpolação por frame, independente do framerate
    local alpha     = 1 - (CFG.aim_smoothing ^ (dt * 60))
    Camera.CFrame   = currentCF:Lerp(targetCF, alpha)
end

-- ============================================================
-- LOOP PRINCIPAL
-- ============================================================
local aimActive = false

UserInputService.InputBegan:Connect(function(input, sink)
    if sink then return end
    if input.UserInputType == CFG.aim_key then
        aimActive = true
    end
end)

UserInputService.InputEnded:Connect(function(input)
    if input.UserInputType == CFG.aim_key then
        aimActive = false
    end
end)

RunService.RenderStepped:Connect(function(dt)
    -- Libera todos os desenhos do frame anterior
    releaseAll()

    if not CFG.esp_enabled and not CFG.aim_enabled then return end

    local targets = getTargets()

    -- ESP
    if CFG.esp_enabled then
        for _, t in ipairs(targets) do
            local topLeft, size, ok = characterBoundingBox(t.char)
            if not ok then continue end

            local _, _, onScreen = worldToScreen(t.root.Position)
            if not onScreen then continue end

            if CFG.esp_boxes then
                drawBox(topLeft, size, CFG.color_enemy, CFG.box_fill_alpha)
            end

            if CFG.esp_health and t.maxHp > 0 then
                drawHealthBar(topLeft, size, t.hp / t.maxHp)
            end

            if CFG.esp_names then
                drawLabel(
                    t.player.DisplayName,
                    Vector2.new(topLeft.X + size.X / 2, topLeft.Y - 14),
                    CFG.color_name, 0.5, 1
                )
            end

            if CFG.esp_distance then
                drawLabel(
                    string.format("[%.0f]", t.distance),
                    Vector2.new(topLeft.X + size.X / 2, topLeft.Y + size.Y + 1),
                    CFG.color_distance, 0.5, 0
                )
            end
        end
    end

    -- Aimbot
    if CFG.aim_enabled and aimActive then
        local best = selectAimTarget(targets)
        if best then
            applyAim(best.bone.Position, dt)
        end
    end
end)

-- ============================================================
-- LIMPEZA AO SAIR / RELOAD
-- ============================================================
Players.LocalPlayer.CharacterRemoving:Connect(function()
    releaseAll()
end)

game:BindToClose(function()
    DrawingLayer:Destroy()
end)
