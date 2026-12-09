-- GPU stress scene for AppleParavirtGPUMetalIOGPUFamily command-buffer overflow
-- Paste into Roblox Studio's Command Bar in Edit mode, then press Play.
-- If the client survives, raise WIDTH/HEIGHT or EMITTERS and re-run.

local Lighting = game:GetService("Lighting")
pcall(function()
	Lighting.Technology = Enum.Technology.Future
end)
Lighting.GlobalShadows = true
Lighting.Brightness = 2

local old = workspace:FindFirstChild("GPUStress")
if old then
	old:Destroy()
end

local folder = Instance.new("Folder")
folder.Name = "GPUStress"
folder.Parent = workspace

local mats = {}
for _, m in ipairs(Enum.Material:GetEnumItems()) do
	if m ~= Enum.Material.Water and m ~= Enum.Material.Air then
		table.insert(mats, m)
	end
end

local WIDTH, HEIGHT = 120, 60 -- 7,200 parts
local SIZE = 2
local EMITTERS = 150
local ORIGIN = Vector3.new(-(WIDTH * SIZE) / 2, 2, -60)

local n = 0
for x = 0, WIDTH - 1 do
	for y = 0, HEIGHT - 1 do
		local p = Instance.new("Part")
		p.Anchored = true
		p.Size = Vector3.new(SIZE, SIZE, 1)
		p.Position = ORIGIN + Vector3.new(x * SIZE, y * SIZE, 0)
		p.Color = Color3.fromHSV(((x * 7 + y * 13) % 360) / 360, 1, 1)
		p.Material = mats[(x * 13 + y * 7) % #mats + 1]
		p.CastShadow = true
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		p.Parent = folder
		n = n + 1
		if n % 200 == 0 then
			task.wait()
		end
	end
end

for _ = 1, EMITTERS do
	local anchor = Instance.new("Part")
	anchor.Anchored = true
	anchor.Transparency = 1
	anchor.CanCollide = false
	anchor.Size = Vector3.new(1, 1, 1)
	anchor.Position = Vector3.new(math.random(-110, 110), math.random(2, 110), -55)
	local a = Instance.new("Attachment")
	a.Parent = anchor
	local pe = Instance.new("ParticleEmitter")
	pe.Rate = 120
	pe.Lifetime = NumberRange.new(1, 2)
	pe.Speed = NumberRange.new(4, 12)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Parent = a
	anchor.Parent = folder
end

local sp = workspace:FindFirstChildOfClass("SpawnLocation")
if not sp then
	sp = Instance.new("SpawnLocation")
	sp.Anchored = true
	sp.Size = Vector3.new(12, 1, 12)
	sp.Parent = workspace
end
sp.CFrame = CFrame.lookAt(Vector3.new(0, 1, 40), Vector3.new(0, 1, -60))

print(("GPUStress: %d parts, %d emitters"):format(n, EMITTERS))
