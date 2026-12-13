--[[
	Author: morefeinn
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Teams = game:GetService("Teams")
local CollectionService = game:GetService("CollectionService")
local PathfindingService = game:GetService("PathfindingService")
local RunService = game:GetService("RunService")
local PhysicsService = game:GetService("PhysicsService")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local Timing = {
	step = 0.1,
	beat = 2,
	plan = 0.25,
	stale = 4,
	lost = 8,
	turn = 0.45,
	ahead = 0.2,
	calm = 2,
	arm = 75,
	teamRetry = 6,
	teamFull = 30,
	trip = 20,
	tripWalk = 150,
	tripRetry = 2,
	tripArm = 12,
	gunRetry = 15,
	extraRetry = 90,
	jam = 0.7,
	repath = 1.2,
	stuck = 1.5,
	threat = 15,
	shot = 0.6,
	arrest = 7.2,
	punch = 0.65,
	blocked = 3,
	chase = 8,
	release = 10,
	progress = 4,
	doors = 2,
}
local Range = {
	direct = 45,
	arrive = 3,
	hit = 9,
	melee = 12,
	sight = 200,
	far = 600,
	near = 45,
	arrest = 7.2,
	taser = 35,
	chase = 35,
	solo = 14,
	leash = 60,
	post = 14,
	rescue = 60,
	punch = 4,
	glide = 45,
	behind = 150,
	hunt = 70,
	click = 30,
}
local Wall = { shoulder = 3.5, depth = 2.8, row = 5 }
local Aim = { body = 1.4, swap = 0.35 }
local Speed = { walk = 16, sprint = 24, glide = 60 }
local GunNames = {
	Guards = { "M4A1", "MP5", "Remington 870" },
	Criminals = { "FAL", "AK-47", "Remington 870" },
	Inmates = { "MP5", "Remington 870" },
}
local Paid = { M4A1 = true, FAL = true }
local BulletGroup = "ClientBullet"

local SightTargets = { Inmates = { "Guards", "Criminals" }, Criminals = { "Guards" }, Guards = { "Criminals" } }
local ShootWords = { guards = "Guards", criminals = "Criminals", inmates = "Inmates" }
local OptionNames = { arrest = true, teleport = true, doors = true, click = true }
local Choices = {
	team = { { "mix", "Mixed" }, { "mine", "Same as mine" }, { "stay", "Don't change" } },
	formation = { { "front", "All in front" }, { "split", "Front and back" } },
}

local flat = Vector3.new(1, 0, 1)

local function readOptions(value)
	local saved = type(value) == "table" and value or {}
	local options = {}

	for name in pairs(OptionNames) do
		options[name] = saved[name] ~= false
	end

	for name, choices in pairs(Choices) do
		options[name] = choices[1][1]

		for _, choice in ipairs(choices) do
			if saved[name] == choice[1] then
				options[name] = choice[1]
			end
		end
	end

	if type(saved.shoot) == "table" then
		options.shoot = {}

		for _, team in ipairs(saved.shoot) do
			if SightTargets[team] then
				options.shoot[#options.shoot + 1] = team
			end
		end
	end

	return options
end

local function describeShoot(shoot)
	if not shoot then
		return "Inmates shoot guards and criminals, criminals shoot guards, guards shoot criminals"
	end

	return #shoot == 0 and "Attackers only" or table.concat(shoot, ", ")
end

local function parts(player)
	local character = player and player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")

	if humanoid and root and humanoid.Health > 0 then
		return character, humanoid, root
	end
end

local function findGun(player, names)
	for _, name in ipairs(names) do
		for _, holder in ipairs({ player.Character, player:FindFirstChildOfClass("Backpack") }) do
			local tool = holder and holder:FindFirstChild(name)

			if tool and tool:IsA("Tool") then
				return tool
			end
		end
	end
end

local function isGun(tool)
	return tool:IsA("Tool") and tool:GetAttribute("FireRate") ~= nil and tool.Name ~= "Taser"
end

local function listGuns(player)
	local guns = {}

	for _, holder in ipairs({ player.Character or false, player:FindFirstChildOfClass("Backpack") or false }) do
		for _, tool in ipairs(holder and holder:GetChildren() or {}) do
			if isGun(tool) then
				guns[#guns + 1] = tool
			end
		end
	end

	return guns
end

local function findAnyGun(player)
	return listGuns(player)[1]
end

local function roundsIn(gun, character)
	local isHeld = gun.Parent == character

	if isHeld and (gun:GetAttribute("Local_ReloadSession") or 0) ~= 0 then
		return 0
	end

	return isHeld and gun:GetAttribute("Local_CurrentAmmo") or gun:GetAttribute("CurrentAmmo") or 1
end

local function killTime(gun, character, distance, health)
	local function read(name, default)
		local value = gun:GetAttribute(name)

		return type(value) == "number" and value or default
	end

	local rounds = roundsIn(gun, character)
	local behavior = gun:GetAttribute("Behavior")
	local isSpent = behavior == "Sniper" and rounds <= 0 and read("StoredAmmo", 1) <= 0

	if distance > read("Range", 1000) or isSpent then
		return math.huge
	end

	local spread = read("SpreadRadius", 0.015) * (behavior == "Sniper" and 22 or 1)
	local chance = math.min(Aim.body / math.max(distance * spread, 0.01), 1)

	if behavior == "Shotgun" then
		chance *= chance
	end

	local reach = math.min(read("AccurateRange", 155) / math.max(distance, 1), 1)
	local harm = read("Damage", 10) * read("ProjectileCount", 1) * chance * reach
	local shots = math.ceil(health / math.max(harm, 0.01))
	local interval = read("FireRate", 0.2) + (gun:GetAttribute("AutoFire") and 0 or 0.05)
	local reloads = math.ceil(math.max(shots - rounds, 0) / math.max(read("MaxAmmo", 10), 1))

	return (gun.Parent == character and 0 or Aim.swap) + (shots - 1) * interval + reloads * read("ReloadTime", 2)
end

local function chooseGun(player, distance, health)
	local character = player.Character
	local held = character and character:FindFirstChildOfClass("Tool")
	local best, bestTime

	for _, gun in ipairs(listGuns(player)) do
		local time = killTime(gun, character, distance, health)

		if time < math.huge and (not bestTime or time < bestTime) then
			best, bestTime = gun, time
		end
	end

	local isReloading = held and isGun(held) and (held:GetAttribute("Local_ReloadSession") or 0) ~= 0

	return isReloading and best and roundsIn(best, character) <= 0 and held or best
end

local function findPad(name, position, team)
	local nearest, distance
	local area = team == "Inmates" and workspace:FindFirstChild("Criminals Spawn")
	local base = area and area:FindFirstChildWhichIsA("BasePart", true)

	for _, pad in ipairs(CollectionService:GetTagged("TouchGiver")) do
		if pad:GetAttribute("ToolName") == name then
			local spot = pad:GetPivot().Position
			local away = (spot - position).Magnitude
			local isOutside = base and (base.Position - spot).Magnitude < 150

			if isOutside then
				continue
			end

			if not distance or away < distance then
				nearest, distance = pad, away
			end
		end
	end

	return nearest
end

local hasBulletGroup = (function()
	local ok, isRegistered = pcall(function()
		return PhysicsService:IsCollisionGroupRegistered(BulletGroup)
	end)

	return ok and isRegistered == true
end)()

local function canSee(from, target, ignored, isSolidOnly)
	local params = RaycastParams.new()

	params.RespectCanCollide = isSolidOnly == true

	if not isSolidOnly and hasBulletGroup then
		params.CollisionGroup = BulletGroup
	end

	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignored

	return workspace:Raycast(from, target - from, params) == nil
end

local function characters()
	local found = {}

	for _, player in ipairs(Players:GetPlayers()) do
		found[#found + 1] = player.Character
	end

	return found
end

local function canWalk(from, goal)
	local ignored = characters()
	local level = Vector3.new(goal.X, from.Y, goal.Z)
	local low = Vector3.new(0, -1.6, 0)

	return canSee(from, level, ignored, true) and canSee(from + low, level + low, ignored, true)
end

local function markDoors(guard, canOpen, now)
	local isGhost = guard.options.doors
	local canPass = canOpen or isGhost

	if guard.canPass ~= canPass or now > guard.doorsAt then
		guard.canPass, guard.doorsAt = canPass, now + Timing.doors

		for _, door in ipairs(CollectionService:GetTagged("Door")) do
			for _, part in ipairs(door:GetDescendants()) do
				if part:IsA("BasePart") and part.CanCollide and not guard.modifiers[part] then
					guard.modifiers[part] = Instance.new("PathfindingModifier")
					guard.modifiers[part].Parent = part
				end
			end
		end
	end

	for part, modifier in pairs(guard.modifiers) do
		if not part.Parent then
			guard.modifiers[part], guard.ghosts[part] = nil, nil

			continue
		end

		if modifier.PassThrough ~= canPass then
			modifier.PassThrough = canPass
		end

		if isGhost and part.CanCollide then
			part.CanCollide, guard.ghosts[part] = false, true
		elseif not isGhost and guard.ghosts[part] then
			part.CanCollide, guard.ghosts[part] = true, nil
		end
	end
end

local function clearDoors(guard)
	for _, modifier in pairs(guard.modifiers) do
		modifier:Destroy()
	end

	for part in pairs(guard.ghosts) do
		part.CanCollide = true
	end

	table.clear(guard.modifiers)
	table.clear(guard.ghosts)
end

local function findRoute(from, goal)
	local path =
		PathfindingService:CreatePath({ AgentRadius = 2, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 6 })
	local ok = pcall(path.ComputeAsync, path, from, goal)

	return ok and path.Status == Enum.PathStatus.Success and path:GetWaypoints() or nil
end

local function planRoute(guard, from, goal)
	guard.isPlanning, guard.plannedAt, guard.goal = true, os.clock(), goal

	task.spawn(function()
		local route = findRoute(from, goal)

		guard.isPlanning = false
		guard.route, guard.index, guard.failed = route, 1, not route and goal or nil
	end)
end

local function cross(guard, goal)
	local character, humanoid, root = parts(Players.LocalPlayer)

	if not root or guard.isCrossing then
		return
	end

	local from = root.Position
	local offset = goal - from
	local rotation = offset.Magnitude > 1 and CFrame.lookAt(Vector3.zero, offset * flat + Vector3.new(0, 0, 0.001))
		or root.CFrame.Rotation

	guard.isCrossing, guard.route, guard.failed, guard.movedFrom = true, nil, nil, nil

	if offset.Magnitude > Range.glide then
		root.CFrame = rotation + goal
		root.AssemblyLinearVelocity = Vector3.zero
		guard.isCrossing = false

		return
	end

	task.spawn(function()
		local solid = {}
		local startedAt, length = os.clock(), offset.Magnitude / Speed.glide

		for _, part in ipairs(character:GetDescendants()) do
			if part:IsA("BasePart") and part.CanCollide then
				solid[part] = true
			end
		end

		while guard.isOn and root.Parent and humanoid.Health > 0 do
			local progress = math.min((os.clock() - startedAt) / math.max(length, 0.05), 1)

			for part in pairs(solid) do
				part.CanCollide = false
			end

			root.CFrame = rotation + from:Lerp(goal, progress)
			root.AssemblyLinearVelocity = Vector3.zero

			if progress >= 1 then
				break
			end

			RunService.Stepped:Wait()
		end

		for part in pairs(solid) do
			part.CanCollide = true
		end

		guard.isCrossing = false
	end)
end

local function stand(guard)
	local _, humanoid = parts(Players.LocalPlayer)

	if humanoid and guard.standing ~= humanoid then
		guard.standing = humanoid

		humanoid:SetStateEnabled(Enum.HumanoidStateType.Seated, false)
	end

	if humanoid and (humanoid.Sit or humanoid.SeatPart) then
		humanoid.Sit = false

		humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
	end
end

local function sitAgain(guard)
	local humanoid = guard.standing

	if humanoid and humanoid.Parent then
		humanoid:SetStateEnabled(Enum.HumanoidStateType.Seated, true)
	end

	guard.standing = nil
end

local function sprint(humanoid)
	if humanoid.WalkSpeed >= Speed.walk - 1 and humanoid.WalkSpeed < Speed.sprint then
		humanoid.WalkSpeed = Speed.sprint
	end
end

local function walk(guard, goal, arrive)
	local _, humanoid, root = parts(Players.LocalPlayer)

	if not root then
		return false
	end

	if guard.isCrossing or humanoid.WalkSpeed < 1 then
		return false
	end

	sprint(humanoid)

	local now = os.clock()
	local offset = (goal - root.Position) * flat

	if offset.Magnitude <= arrive and math.abs(goal.Y - root.Position.Y) < 8 then
		guard.route, guard.blockedAt, guard.nearGoal = nil, nil, nil
		humanoid:MoveTo(root.Position)

		return true
	end

	if not guard.movedFrom or (root.Position - guard.movedFrom).Magnitude > 2 then
		guard.movedFrom, guard.movedAt, guard.blockedAt = root.Position, now, nil
	elseif now - guard.movedAt > Timing.stuck then
		guard.movedAt, guard.route, guard.plannedAt = now, nil, 0
		guard.blockedAt = guard.blockedAt or now
		humanoid.Jump = true
	end

	if not guard.nearGoal or (guard.nearGoal - goal).Magnitude > 8 then
		guard.nearGoal, guard.nearest, guard.nearedAt = goal, offset.Magnitude, now
	elseif offset.Magnitude < guard.nearest - 2 then
		guard.nearest, guard.nearedAt = offset.Magnitude, now
	end

	local isLost = now - guard.nearedAt > Timing.progress
	local hasNoRoute = guard.failed and (guard.failed - goal).Magnitude < 8
	local isBlocked = guard.blockedAt and now - guard.blockedAt > Timing.blocked - Timing.stuck

	if not guard.options.teleport then
		if hasNoRoute or isBlocked then
			guard.failed, guard.blockedAt = nil, nil

			humanoid:MoveTo(goal)
		end
	elseif hasNoRoute or isBlocked or isLost or offset.Magnitude > Range.behind then
		guard.blockedAt, guard.nearGoal = nil, nil

		cross(guard, goal + Vector3.new(0, humanoid.HipHeight > 0 and 1 or 0.5, 0))

		return false
	end

	local isClose = offset.Magnitude < Range.direct and math.abs(goal.Y - root.Position.Y) < 4

	if isClose and canWalk(root.Position, goal) then
		guard.route = nil
		humanoid:MoveTo(goal)

		return false
	end

	local isStale = not guard.route or (guard.goal - goal).Magnitude > 8

	if isStale and not guard.isPlanning and now - (guard.plannedAt or 0) > Timing.repath then
		planRoute(guard, root.Position, goal)
	end

	local route = guard.route
	local point = route and route[guard.index]

	while point and ((point.Position - root.Position) * flat).Magnitude < Range.arrive do
		guard.index += 1
		point = route[guard.index]
	end

	if point then
		if point.Action == Enum.PathWaypointAction.Jump and root.Position.Y < point.Position.Y then
			humanoid.Jump = true
		end

		humanoid:MoveTo(point.Position)
	elseif route then
		guard.route = nil
	end

	return false
end

local function requestTeam(team)
	local ok, accepted = pcall(function()
		return ReplicatedStorage.Remotes.RequestTeamChange:InvokeServer(team, 1)
	end)

	return ok and accepted == true
end

local function criminalBase()
	local base = workspace:FindFirstChild("Criminals Spawn")

	return base and base:FindFirstChildWhichIsA("BasePart", true)
end

local function isOnTeam(player, name)
	return player.Team ~= nil and player.Team.Name == name
end

local function hasTeam(player)
	return player.Team ~= nil and player.Team.Name ~= "Neutral"
end

local function chooseTeam(guard, leader, plan)
	local own = Players.LocalPlayer

	if guard.isStranded and guard.options.team ~= "stay" then
		return "Inmates"
	end

	if guard.options.team == "mix" then
		return plan.teams[tostring(own.UserId)] or not hasTeam(own) and "Inmates" or nil
	end

	if hasTeam(leader) and (guard.options.team == "mine" or not hasTeam(own)) then
		return leader.Team.Name
	end

	return not hasTeam(own) and "Inmates" or nil
end

local function turnCriminal(guard, now)
	local goal = criminalBase()
	local _, _, root = parts(Players.LocalPlayer)

	if not goal or not root or now < guard.tripAt then
		return false
	end

	local isTeleporting = guard.options.teleport
	local away = ((goal.Position - root.Position) * flat).Magnitude

	guard.trip = guard.trip or { startedAt = now, jumpedAt = -math.huge }

	if now - guard.trip.startedAt > (isTeleporting and Timing.trip or Timing.tripWalk) then
		guard.trip, guard.tripAt, guard.isReturning = nil, now + Timing.teamFull, isTeleporting

		return false
	end

	if isTeleporting and away > Range.glide then
		if now - guard.trip.jumpedAt > Timing.tripRetry then
			guard.trip.jumpedAt = now

			cross(guard, goal.Position + Vector3.new(0, goal.Size.Y / 2 + 4, 0))
		end

		return true
	end

	walk(guard, goal.Position + Vector3.new(math.sin(now * 3) * 3, goal.Size.Y / 2 + 3, math.cos(now * 3) * 3), 1)

	return true
end

local function joinTeam(guard, leader, plan, now)
	local own = Players.LocalPlayer
	local isIdle = not hasTeam(own)
	local wanted = chooseTeam(guard, leader, plan)

	if guard.trip and wanted ~= "Criminals" then
		guard.trip, guard.isReturning = nil, guard.options.teleport
	end

	if not wanted or own.Team and own.Team.Name == wanted then
		return false
	end

	if wanted == "Criminals" and isOnTeam(own, "Inmates") then
		return turnCriminal(guard, now)
	end

	if now < guard.askAt then
		return false
	end

	guard.askAt = now + Timing.teamRetry

	local first = wanted == "Guards" and "Guards" or "Inmates"

	task.spawn(function()
		if requestTeam(Teams:FindFirstChild(first)) then
			return
		end

		if not isIdle then
			guard.askAt = os.clock() + Timing.teamFull
		elseif not requestTeam(Teams:FindFirstChild(first == "Guards" and "Inmates" or "Guards")) then
			guard.report("Both teams are full, trying again")
		end
	end)

	return false
end

local function fetchGun(guard, team, now)
	local player = Players.LocalPlayer
	local _, _, root = parts(player)
	local fetch = guard.fetch

	if not root then
		return true
	end

	if fetch and findGun(player, { fetch.name }) then
		guard.isSingle = guard.isSingle or #listGuns(player) <= fetch.guns
		guard.fetch, fetch = nil, nil
	end

	if now < guard.skipGunsUntil then
		return true
	end

	if not fetch then
		local names = GunNames[team] or GunNames.Inmates
		local hasGun = findGun(player, names) ~= nil

		for _, name in ipairs(guard.isSingle and hasGun and {} or names) do
			local isWanted = not Paid[name] and not guard.tried[name] and not findGun(player, { name })
			local pad = isWanted and findPad(name, root.Position, team)

			if pad then
				fetch = {
					name = name,
					position = pad:GetPivot().Position,
					startedAt = now,
					guns = #listGuns(player),
				}

				break
			end
		end

		if not fetch then
			table.clear(guard.tried)

			guard.skipGunsUntil = now + (hasGun and Timing.extraRetry or Timing.gunRetry)

			if not findAnyGun(player) then
				guard.report("No gun in reach, trying again soon")
			end

			return true
		end

		guard.fetch, guard.failed = fetch, nil
	end

	if fetch.arrivedAt then
		local isOff = math.floor((now - fetch.arrivedAt) * 1.5) % 2 == 1
		local _, humanoid = parts(player)

		humanoid:MoveTo(fetch.position + (isOff and Vector3.new(0, 0, 4) or Vector3.zero))
	elseif walk(guard, fetch.position + Vector3.new(0, 2, 0), 3) then
		fetch.arrivedAt = now
	end

	local distance = (fetch.position - root.Position).Magnitude
	local isUnreachable = guard.failed and (guard.failed - fetch.position).Magnitude < 1

	if
		isUnreachable
		or (fetch.arrivedAt and now - fetch.arrivedAt > 5)
		or now - fetch.startedAt > 60 + distance / 10
	then
		guard.tried[fetch.name], guard.fetch = true, nil
	end

	return false
end

local function canHurt(player, victim, isMelee)
	if player.Team == victim.Team then
		return isMelee and victim.Team ~= Teams:FindFirstChild("Guards")
	end

	return true
end

local function isOutsider(guard, player)
	return player ~= guard.leader
		and player ~= Players.LocalPlayer
		and not guard.crew[tostring(player.UserId)]
		and parts(player) ~= nil
end

local function mayShoot(player, side)
	local own, team = side or Players.LocalPlayer.Team, player.Team

	if not own or own == team then
		return false
	end

	if own.Name ~= "Guards" then
		return true
	end

	return team ~= nil and (team.Name == "Criminals" or player.Character:GetAttribute("Hostile") == true)
end

local function arrestState(player, side)
	local character = parts(player)
	local team = player.Team and player.Team.Name

	if
		not character
		or character:FindFirstChildOfClass("ForceField")
		or character:GetAttribute("Arrested")
		or not side
		or side.Name ~= "Guards"
	then
		return nil
	end

	if team == "Criminals" then
		return "ready"
	end

	if team ~= "Inmates" then
		return nil
	end

	if character:GetAttribute("Hostile") then
		return character:GetAttribute("Tased") and "ready" or "taser"
	end

	return character:GetAttribute("Trespassing") and "ready" or nil
end

local function arrest(holder, player)
	local now = os.clock()
	local _, _, root = parts(Players.LocalPlayer)
	local _, _, other = parts(player)

	if
		holder.isArresting
		or now - (holder.arrestedAt or -math.huge) < Timing.arrest
		or not root
		or not other
		or (root.Position - other.Position).Magnitude > Range.arrest
	then
		return false
	end

	holder.isArresting = true

	task.spawn(function()
		local ok, accepted = pcall(function()
			return ReplicatedStorage.Remotes.ArrestPlayer:InvokeServer(player, 1)
		end)

		if ok and accepted then
			holder.arrestedAt = os.clock()
		end

		task.wait(0.25)

		holder.isArresting = false
	end)

	return true
end

local function arrestNearby(holder, isAllowed)
	for _, player in ipairs(Players:GetPlayers()) do
		if
			player ~= Players.LocalPlayer
			and isAllowed(player)
			and arrestState(player, Players.LocalPlayer.Team) == "ready"
		then
			if arrest(holder, player) then
				return true
			end
		end
	end

	return false
end

local function blame(guard, victim, position)
	local now = os.clock()
	local best, bestDistance

	for index = #guard.shots, 1, -1 do
		local shot = guard.shots[index]

		if now - shot.at > Timing.shot then
			table.remove(guard.shots, index)
		elseif (shot.to - position).Magnitude < Range.hit then
			for _, player in ipairs(Players:GetPlayers()) do
				local _, _, root = parts(player)

				if root and isOutsider(guard, player) and canHurt(player, victim, false) then
					local distance = (root.Position - shot.from).Magnitude

					if distance < Range.hit and (not bestDistance or distance < bestDistance) then
						best, bestDistance = player, distance
					end
				end
			end
		end
	end

	if not best then
		for _, player in ipairs(Players:GetPlayers()) do
			local _, _, root = parts(player)

			if root and isOutsider(guard, player) and canHurt(player, victim, true) then
				local distance = (root.Position - position).Magnitude

				if distance < Range.melee and (not bestDistance or distance < bestDistance) then
					best, bestDistance = player, distance
				end
			end
		end
	end

	if best then
		guard.threats[best] = now
	end
end

local function watchDanger(holder)
	local health = {}
	local shots = ReplicatedStorage.GunRemotes.ReplicateEvent.OnClientEvent:Connect(function(bullets)
		for _, bullet in ipairs(type(bullets) == "table" and bullets or {}) do
			if type(bullet) == "table" and typeof(bullet[1]) == "Vector3" and typeof(bullet[2]) == "Vector3" then
				holder.shots[#holder.shots + 1] = { from = bullet[1], to = bullet[2], at = os.clock() }
			end
		end

		while #holder.shots > 60 do
			table.remove(holder.shots, 1)
		end
	end)

	local function check(player)
		local _, humanoid, root = parts(player)
		local last = health[player]

		if not humanoid then
			health[player] = nil

			return
		end

		if last and last.humanoid == humanoid and humanoid.Health < last.health - 0.5 then
			blame(holder, player, root.Position)
		end

		health[player] = { humanoid = humanoid, health = humanoid.Health }
	end

	local beat = RunService.Heartbeat:Connect(function()
		check(holder.leader)

		for _, userId in ipairs(holder.order) do
			local player = Players:GetPlayerByUserId(tonumber(userId))

			if player and player ~= holder.leader then
				check(player)
			end
		end
	end)

	return function()
		shots:Disconnect()
		beat:Disconnect()
	end
end

local function letThrough(holder, isSeeThrough)
	local originals, bodies, readAt = {}, {}, -math.huge

	local function read()
		table.clear(bodies)

		for _, player in ipairs(Players:GetPlayers()) do
			local isOwn = player == holder.leader or holder.crew[tostring(player.UserId)]

			if isOwn and player ~= Players.LocalPlayer and player.Character then
				for _, part in ipairs(player.Character:GetDescendants()) do
					if part:IsA("BasePart") then
						bodies[#bodies + 1] = part
						originals[part] = originals[part] or { part.CanCollide, part.CanQuery }
					end
				end
			end
		end

		for part in pairs(originals) do
			if not part.Parent then
				originals[part] = nil
			end
		end
	end

	local connection = RunService.Stepped:Connect(function()
		if os.clock() - readAt > 1 then
			readAt = os.clock()

			read()
		end

		for _, part in ipairs(bodies) do
			if part.CanCollide then
				part.CanCollide = false
			end

			if part.CanQuery then
				part.CanQuery = false
			end

			if isSeeThrough then
				part.LocalTransparencyModifier = 0.6
			end
		end
	end)

	return function()
		connection:Disconnect()

		for part, original in pairs(originals) do
			part.CanCollide, part.CanQuery = original[1], original[2]

			if isSeeThrough then
				part.LocalTransparencyModifier = 0
			end
		end
	end
end

local function holdsWeapon(player)
	local tool = player.Character and player.Character:FindFirstChildOfClass("Tool")

	return tool ~= nil and isGun(tool)
end

local function isActiveThreat(holder, player, now, distance, isHolding)
	local at = holder.threats[player]

	if not at then
		return false
	end

	if now - at > Timing.threat or not player.Parent then
		holder.threats[player] = nil

		return false
	end

	return distance < Range.leash or (distance < Range.far and isHolding)
end

local function findOpening(guard, character, enemy, from)
	local ignored = { character, enemy, guard.leader.Character }

	for _, userId in ipairs(guard.order) do
		local mate = Players:GetPlayerByUserId(tonumber(userId))

		ignored[#ignored + 1] = mate and mate.Character
	end

	for _, name in ipairs({ "Torso", "UpperTorso", "Head", "Right Leg", "Left Leg" }) do
		local part = enemy:FindFirstChild(name)
		local isOpen = part
			and canSee(from, part.Position, ignored)
			and canSee(from + Vector3.new(0, 1.5, 0), part.Position, ignored)

		if isOpen then
			return part
		end
	end
end

local function isSightTarget(holder, player, distance, isHolding)
	local own, team = holder.leader.Team, player.Team
	local shoot = holder.options.shoot

	if distance > (isHolding and Range.far or Range.sight) or not own or not team then
		return false
	end

	if table.find(shoot or SightTargets[own.Name] or {}, team.Name) then
		return true
	end

	return shoot == nil and own.Name == "Guards" and team.Name == "Inmates" and findAnyGun(player) ~= nil
end

local function listEnemies(holder, now)
	local leader = holder.leader
	local _, _, root = parts(leader)
	local found = {}

	if not root or not leader.Team then
		return found
	end

	local everyone = characters()

	for _, player in ipairs(Players:GetPlayers()) do
		local enemy, _, enemyRoot = parts(player)

		if enemyRoot and isOutsider(holder, player) and not enemy:GetAttribute("Arrested") then
			local offset = enemyRoot.Position - root.Position
			local isHolding = holdsWeapon(player)
			local userId = tostring(player.UserId)
			local kind = isActiveThreat(holder, player, now, offset.Magnitude, isHolding) and "threat"
				or holder.targets[userId] and "target"
				or isSightTarget(holder, player, offset.Magnitude, isHolding) and "sighted"

			if kind then
				local head = enemy:FindFirstChild("Head") or enemyRoot
				local isExposed = canSee(head.Position, root.Position, everyone)
				local weight = (isHolding and 4 or findAnyGun(player) and 2 or 1)
					* (kind == "threat" and 3 or 1)
					* (isExposed and 2 or 1)

				found[#found + 1] = {
					player = player,
					userId = userId,
					enemy = enemy,
					kind = kind,
					offset = offset,
					distance = offset.Magnitude,
					isHolding = isHolding,
					isExposed = isExposed,
					isTarget = holder.targets[userId] == true,
					isShielded = enemy:FindFirstChildOfClass("ForceField") ~= nil,
					isNear = offset.Magnitude < Range.near
						or kind == "threat"
						or (isExposed and isHolding and kind ~= "target"),
					danger = weight / (1 + offset.Magnitude / 120) * (userId == holder.first and 1.3 or 1),
				}
			end
		end
	end

	table.sort(found, function(a, b)
		if a.danger ~= b.danger then
			return a.danger > b.danger
		end

		return a.userId < b.userId
	end)

	return found
end

local function level(vector)
	local direction = vector * flat

	return direction.Magnitude > 0.01 and direction.Unit or Vector3.new(0, 0, -1)
end

local function rightOf(direction)
	return Vector3.new(-direction.Z, 0, direction.X)
end

local Layout = {
	{ 1, 0, 0 },
	{ 2, 0, 0 },
	{ 2, 1, 0 },
	{ 2, 2, 0 },
	{ 2, 2, 1 },
	{ 2, 2, 2 },
	{ 3, 2, 2 },
	{ 3, 3, 2 },
}

local function arrange(count, isSplit, formation)
	local spots = {}

	if formation == "front" then
		for index = 1, count do
			local row = math.ceil(index / Wall.row)
			local width = math.min(Wall.row, count - (row - 1) * Wall.row)
			local across = (index - 1) % Wall.row + 1 - (width + 1) / 2

			spots[index] = { face = 1, across = across * Wall.shoulder, ahead = Wall.depth * row }
		end

		return spots
	end

	local rows = isSplit and count == 2 and { 1, 1, 0 } or Layout[math.min(count, #Layout)]

	for row = 1, 2 do
		for index = 1, rows[row] do
			spots[#spots + 1] =
				{ face = row, across = (index - (rows[row] + 1) / 2) * Wall.shoulder, ahead = Wall.depth }
		end
	end

	for index = 1, rows[3] do
		spots[#spots + 1] = { face = 2 + index, across = 0, ahead = Wall.depth }
	end

	for index = 1, count - #spots do
		local across = (index % 2 == 1 and 1 or -1) * math.ceil(index / 2) * Wall.shoulder

		spots[#spots + 1] = { face = 1, across = across - Wall.shoulder / 2, ahead = Wall.depth * 2 }
	end

	return spots
end

local function readFaces(plan, leaderRoot)
	local function toward(userId)
		local _, _, root = parts(userId and Players:GetPlayerByUserId(tonumber(userId)))

		return root and level(root.Position - leaderRoot.Position)
	end

	local front = toward(plan.first) or level(Vector3.new(plan.facing[1], 0, plan.facing[2]))
	local back = toward(plan.second) or -front

	if back:Dot(-front) > 0.7 then
		return { front, back, rightOf(front), -rightOf(front) }
	end

	return { front, back, -front, -back }
end

local function readPost(plan, spot, leaderRoot)
	local faces = readFaces(plan, leaderRoot)

	if not spot then
		return -faces[1] * Wall.depth * 2, faces[1]
	end

	local direction = faces[spot.face]

	return direction * spot.ahead + rightOf(direction) * spot.across, direction
end

local function turnWith(holder, now)
	local _, _, root = parts(holder.leader)
	local look = root and level(root.CFrame.LookVector)

	if not look then
		return
	end

	if not holder.facing then
		holder.facing = look
	end

	if not holder.look or holder.look:Dot(look) < 0.97 then
		holder.look, holder.lookAt = look, now
	end

	if now - holder.lookAt > Timing.turn then
		holder.facing = look
	end
end

local function ownedGuns(player, team)
	local count, missing = 0, 0

	for _, name in ipairs(GunNames[team] or GunNames.Inmates) do
		if findGun(player, { name }) then
			count += 1
		elseif not Paid[name] then
			missing += 1
		end
	end

	return count, missing
end

local function readSquad(holder)
	local leader = holder.leader
	local _, _, leaderRoot = parts(leader)
	local squad = {}

	for _, userId in ipairs(holder.order) do
		local player = Players:GetPlayerByUserId(tonumber(userId))
		local character, humanoid, root = parts(player)

		if root and leaderRoot and hasTeam(player) then
			local kit = holder.kits[userId]
			local count, missing = ownedGuns(player, player.Team.Name)

			if kit and os.clock() - kit.at < Timing.lost then
				count, missing = kit.guns, kit.missing
			end

			squad[#squad + 1] = {
				userId = userId,
				player = player,
				character = character,
				root = root,
				health = humanoid.Health,
				distance = (root.Position - leaderRoot.Position).Magnitude,
				guns = count,
				missing = missing,
				role = { job = "hold" },
			}
		end
	end

	return squad, leaderRoot
end

local function nearestFree(squad, position, isAllowed)
	local best, bestDistance

	for _, member in ipairs(squad) do
		local distance = (member.root.Position - position).Magnitude

		if member.role.job == "hold" and isAllowed(member) and (not bestDistance or distance < bestDistance) then
			best, bestDistance = member, distance
		end
	end

	return best
end

local function keepOrPick(holder, squad, job, entry, isAllowed)
	for _, member in ipairs(squad) do
		local last = holder.roles[member.userId]

		if
			last
			and last.job == job
			and last.enemy == entry.userId
			and member.role.job == "hold"
			and isAllowed(member)
		then
			return member
		end
	end

	return nearestFree(squad, entry.enemy:FindFirstChild("HumanoidRootPart").Position, isAllowed)
end

local function canArm(holder, member, now)
	local arming = holder.arming[member.userId]

	if
		not arming
		or arming.guns ~= member.guns
		or arming.character ~= member.character
		or now - arming.at > Timing.arm + Timing.extraRetry
	then
		return true
	end

	return now - arming.at < Timing.arm
end

local function assignArming(holder, squad, isCalm, now)
	local away, limit = 0, math.max(1, math.floor(#squad / 2))

	holder.calmAt = isCalm and (holder.calmAt or now) or nil

	local isSafe = isCalm and (#squad > 1 or now - holder.calmAt > Timing.calm)

	for pass = 1, 2 do
		for _, member in ipairs(squad) do
			local last = holder.roles[member.userId]
			local isArming = last ~= nil and last.job == "arm"
			local isNeeded = member.missing > 0
				and (member.guns == 0 or isSafe and not isOnTeam(member.player, "Criminals"))
				and canArm(holder, member, now)
			local isTurn = away < (member.guns == 0 and limit or 1)

			if isNeeded and isTurn and member.role.job == "hold" and (pass == 2 or isArming) then
				local arming = holder.arming[member.userId]
				local isStale = arming and now - arming.at > Timing.arm

				if not arming or arming.guns ~= member.guns or arming.character ~= member.character or isStale then
					holder.arming[member.userId] = { at = now, guns = member.guns, character = member.character }
				end

				member.role.job = "arm"
				away += 1
			end
		end
	end
end

local function hasShooter(squad, entry)
	for _, member in ipairs(squad) do
		if member.distance < Range.leash and mayShoot(entry.player, member.player.Team) then
			return true
		end
	end

	return false
end

local function assignResponders(holder, squad, enemies, now)
	local isSolo = #squad == 1
	local room = isSolo and 1 or math.floor(#squad / 2)
	local isPressed = false

	for _, entry in ipairs(enemies) do
		isPressed = isPressed or (entry.isNear and not entry.isTarget)
	end

	local function isClose(member)
		return member.distance < Range.leash
	end

	for _, entry in ipairs(enemies) do
		local function canCapture(member)
			return isClose(member) and arrestState(entry.player, member.player.Team) ~= nil
		end

		local function canBrawl(member)
			return isClose(member)
				and not mayShoot(entry.player, member.player.Team)
				and canHurt(entry.player, member.player, true)
		end

		local since = holder.captures[entry.userId]
		local isGivenUp = since and now - since > Timing.chase and now - since < Timing.chase + Timing.release
		local reach = isSolo and Range.solo or Range.chase
		local isHostile = entry.player.Team.Name ~= "Inmates"
			or entry.enemy:GetAttribute("Hostile")
			or entry.kind == "threat"
		local isReachable = room > 0 and entry.distance < reach
		local isArrestable = isReachable and holder.options.arrest and isHostile and not isGivenUp
		local member = isArrestable and keepOrPick(holder, squad, "capture", entry, canCapture)
		local isCapture = member ~= nil and member ~= false

		if not member and isReachable and entry.kind == "threat" and not hasShooter(squad, entry) then
			member = keepOrPick(holder, squad, "hunt", entry, canBrawl)
		end

		if member then
			room -= 1
			member.role = { job = isCapture and "capture" or "hunt", enemy = entry.userId }
			entry.isTaken = isCapture

			if isCapture and (not since or now - since > Timing.chase + Timing.release) then
				holder.captures[entry.userId] = now
			end
		end
	end

	for _ = 1, #squad do
		for _, entry in ipairs(enemies) do
			local isOpen = entry.isTarget and not entry.isTaken

			if isOpen and room > 0 and not (isSolo and isPressed) then
				local member = keepOrPick(holder, squad, "hunt", entry, function(guard)
					return mayShoot(entry.player, guard.player.Team)
				end) or keepOrPick(holder, squad, "hunt", entry, function(guard)
					return canHurt(entry.player, guard.player, true)
				end)

				if member then
					room -= 1
					member.role = { job = "hunt", enemy = entry.userId }
				end
			end
		end
	end
end

local function assignAim(holder, squad, enemies)
	local load = {}
	local everyone = characters()

	for _, member in ipairs(squad) do
		local head = member.character:FindFirstChild("Head")
		local best, bestScore

		for index, entry in ipairs(head and member.role.job == "hold" and enemies or {}) do
			if index > 6 then
				break
			end

			local isSpared = entry.isTaken and (not entry.isHolding or entry.enemy:GetAttribute("Tased"))
			local body = entry.enemy:FindFirstChild("Torso") or entry.enemy:FindFirstChild("HumanoidRootPart")
			local score = entry.danger / (1 + (load[entry.userId] or 0))

			if
				not isSpared
				and not entry.isShielded
				and mayShoot(entry.player, member.player.Team)
				and (not bestScore or score > bestScore)
				and canSee(head.Position, body.Position, everyone)
			then
				best, bestScore = entry, score
			end
		end

		if best then
			load[best.userId] = (load[best.userId] or 0) + 1
			member.role.enemy = best.userId
		end
	end
end

local function assignSpots(holder, squad, plan, leaderRoot)
	local wall = {}

	for _, member in ipairs(squad) do
		if member.role.job == "hold" and member.distance < Range.near then
			wall[#wall + 1] = member
		end
	end

	local spots = #wall > 0 and arrange(#wall, plan.second ~= nil, holder.options.formation) or {}
	local pairings = {}

	for index, spot in ipairs(spots) do
		local goal = leaderRoot.Position + (readPost(plan, spot, leaderRoot))

		for _, member in ipairs(wall) do
			local last = holder.roles[member.userId]
			local isKept = last and last.spot == index and holder.count == #wall
			local weakness = spot.face == 1 and (100 - member.health) / 15 or 0

			pairings[#pairings + 1] = {
				member = member,
				index = index,
				cost = ((goal - member.root.Position) * flat).Magnitude + weakness - (isKept and 2 or 0),
			}
		end
	end

	table.sort(pairings, function(a, b)
		if a.cost ~= b.cost then
			return a.cost < b.cost
		end

		if a.index ~= b.index then
			return a.index < b.index
		end

		return a.member.userId < b.member.userId
	end)

	local taken = {}

	for _, pairing in ipairs(pairings) do
		if not taken[pairing.index] and not pairing.member.role.spot then
			taken[pairing.index] = true
			pairing.member.role.spot = pairing.index
		end
	end

	plan.count = #wall
end

local function planTeams(holder, isCalm)
	local teams, guards, others, idle = {}, {}, {}, {}

	if holder.options.team ~= "mix" then
		return teams
	end

	for _, userId in ipairs(holder.order) do
		local player = Players:GetPlayerByUserId(tonumber(userId))
		local group = player and (not hasTeam(player) and idle or player.Team.Name == "Guards" and guards or others)

		if group then
			group[#group + 1] = userId
		end
	end

	local room = math.floor((#guards + #others + #idle) / 2) - #guards

	for _, userId in ipairs(idle) do
		teams[userId] = room > 0 and "Guards" or "Inmates"
		room -= 1
	end

	if not isCalm or #idle > 0 then
		return teams
	end

	local inmates, criminals = {}, {}

	for _, userId in ipairs(others) do
		local group = isOnTeam(Players:GetPlayerByUserId(tonumber(userId)), "Criminals") and criminals or inmates

		group[#group + 1] = userId
	end

	holder.criminal = criminals[1] or holder.criminal

	if room > 0 then
		local mover = inmates[1] ~= holder.criminal and inmates[1] or inmates[2] or criminals[2]

		if mover then
			teams[mover] = "Guards"
		end
	elseif room < 0 then
		teams[guards[#guards]] = "Inmates"
	elseif #criminals == 0 and #inmates > 1 then
		teams[table.find(inmates, holder.criminal) and holder.criminal or inmates[#inmates]] = "Criminals"
	end

	return teams
end

local function makePlan(holder, now)
	turnWith(holder, now)

	local squad, leaderRoot = readSquad(holder)
	local facing = holder.facing or Vector3.new(0, 0, -1)
	local plan = {
		facing = { math.floor(facing.X * 100 + 0.5) / 100, math.floor(facing.Z * 100 + 0.5) / 100 },
		count = 0,
		roles = {},
		teams = {},
	}

	if not leaderRoot then
		return plan
	end

	local enemies = listEnemies(holder, now)
	local front

	for _, entry in ipairs(enemies) do
		if entry.isNear then
			local direction = level(entry.offset)

			if not plan.first then
				plan.first, front = entry.userId, direction
			elseif not plan.second and direction:Dot(front) < 0.34 then
				plan.second = entry.userId
			end
		end
	end

	plan.teams = planTeams(holder, plan.first == nil)

	assignResponders(holder, squad, enemies, now)
	assignArming(holder, squad, plan.first == nil, now)
	assignAim(holder, squad, enemies)
	assignSpots(holder, squad, plan, leaderRoot)

	for _, member in ipairs(squad) do
		plan.roles[member.userId] = member.role
	end

	holder.first, holder.roles, holder.count = plan.first, plan.roles, plan.count

	return plan
end

local function shootAt(guard, api, humanoid, character, gun, body)
	local now = os.clock()

	if gun.Parent ~= character then
		guard.firedAt, guard.ammo = now, nil

		api.player.stopAttack()
		humanoid:EquipTool(gun)

		return
	end

	local ammo = gun:GetAttribute("Local_CurrentAmmo") or 1
	local rate = gun:GetAttribute("FireRate") or 0.2

	if (gun:GetAttribute("Local_ReloadSession") or 0) ~= 0 then
		guard.firedAt = now

		return api.player.stopAttack()
	end

	if ammo ~= guard.ammo then
		guard.ammo, guard.firedAt = ammo, now
	elseif now - (guard.firedAt or now) > math.max(Timing.jam, rate * 3) then
		guard.firedAt = now

		return api.player.stopAttack()
	end

	if ammo <= 0 then
		api.player.attack(body, 0.5)
	else
		api.player.attack(body, gun:GetAttribute("AutoFire") ~= true and math.max(rate, 0.05) or nil)
	end
end

local function rest(guard, api)
	guard.firedAt, guard.ammo = nil, nil

	api.player.stopAttack()
end

local function punch(guard, threat)
	local now = os.clock()
	local _, _, root = parts(Players.LocalPlayer)
	local _, _, enemyRoot = parts(threat)

	if not root or not enemyRoot or now - (guard.punchedAt or 0) < Timing.punch then
		return
	end

	if (root.Position - enemyRoot.Position).Magnitude < Range.punch then
		guard.punchedAt = now

		ReplicatedStorage.meleeEvent:FireServer(threat, 1, 1)
	end
end

local function flankPoint(guard, threat)
	local character, _, root = parts(Players.LocalPlayer)
	local enemy, _, enemyRoot = parts(threat)
	local _, _, leaderRoot = parts(guard.leader)

	if not root or not enemyRoot then
		return nil
	end

	local best, bestScore

	for step = 0, 11 do
		local spot = enemyRoot.Position + CFrame.Angles(0, step * math.pi / 6, 0).LookVector * 7

		if canSee(spot, enemyRoot.Position, characters()) then
			local isClear = canSee(spot, enemyRoot.Position, { character, enemy })
			local room = leaderRoot and (spot - leaderRoot.Position).Magnitude or 0
			local score = (spot - root.Position).Magnitude - room + (isClear and 0 or 20)

			if not bestScore or score < bestScore then
				best, bestScore = spot, score
			end
		end
	end

	return best or enemyRoot.Position
end

local function fight(guard, api, threat)
	local player = Players.LocalPlayer
	local character, humanoid, root = parts(player)
	local enemy, enemyHumanoid, enemyRoot = parts(threat)
	local head = character and character:FindFirstChild("Head")

	if not head or not enemyRoot or enemy:FindFirstChildOfClass("ForceField") or not mayShoot(threat) then
		rest(guard, api)

		return false
	end

	local gun = chooseGun(player, (enemyRoot.Position - root.Position).Magnitude, enemyHumanoid.Health)
	local body = gun and findOpening(guard, character, enemy, head.Position)

	if not body then
		rest(guard, api)

		return false
	end

	if guard.threats[threat] then
		guard.threats[threat] = os.clock()
	end

	shootAt(guard, api, humanoid, character, gun, body)

	return true
end

local function capture(guard, api, suspect)
	local character, humanoid, root = parts(Players.LocalPlayer)
	local enemy, _, enemyRoot = parts(suspect)
	local state = enemyRoot and arrestState(suspect, Players.LocalPlayer.Team)
	local head = character and character:FindFirstChild("Head")

	if not state or not head or os.clock() - (guard.arrestedAt or -math.huge) < Timing.arrest then
		return false
	end

	local taser = findGun(Players.LocalPlayer, { "Taser" })
	local distance = (enemyRoot.Position - root.Position).Magnitude
	local isTased = enemy:GetAttribute("Tased") == true
	local isHolding = holdsWeapon(suspect)
	local isCharged = taser ~= nil and roundsIn(taser, character) > 0
	local isNeeded = not isTased and (state == "taser" or isHolding)

	if isNeeded and not isCharged and (isHolding or not taser) then
		return false
	end

	if isNeeded then
		local body = findOpening(guard, character, enemy, head.Position)

		if body and distance < Range.taser then
			shootAt(guard, api, humanoid, character, taser, body)
		else
			rest(guard, api)
		end

		walk(guard, not body and flankPoint(guard, suspect) or enemyRoot.Position, 5)

		return true
	end

	rest(guard, api)

	if not arrest(guard, suspect) then
		walk(guard, enemyRoot.Position, 3)
	end

	return true
end

local function hunt(guard, api, enemy)
	local player = Players.LocalPlayer
	local _, _, root = parts(player)
	local _, _, enemyRoot = parts(enemy)

	if not root or not enemyRoot or not canHurt(enemy, player, true) then
		return false
	end

	if enemy.Team == player.Team or not findAnyGun(player) then
		rest(guard, api)
		punch(guard, enemy)
		walk(guard, enemyRoot.Position, 2)

		return true
	end

	local isPlaced = fight(guard, api, enemy) and (enemyRoot.Position - root.Position).Magnitude < Range.hunt

	walk(guard, isPlaced and root.Position or enemyRoot.Position, 3)

	return true
end

local function reach(from, offset)
	local params = RaycastParams.new()

	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = characters()

	local hit = workspace:Raycast(from, offset, params)

	return hit and offset.Unit * math.max(hit.Distance - 1, 0) or offset
end

local function releasePost(guard)
	local _, humanoid = parts(Players.LocalPlayer)

	guard.post = nil

	if humanoid and not humanoid.AutoRotate then
		humanoid.AutoRotate = true
	end
end

local function postPoint(leaderRoot, post)
	return leaderRoot.Position + leaderRoot.AssemblyLinearVelocity * flat * Timing.ahead + post.offset
end

local function comeBack(guard, plan, now)
	local player = Players.LocalPlayer
	local _, _, root = parts(player)
	local _, _, leaderRoot = parts(guard.leader)

	if isOnTeam(player, "Criminals") and guard.trip then
		guard.trip, guard.isReturning, guard.turnedAt = nil, guard.options.teleport, now
	end

	if not guard.isReturning or not root or not leaderRoot then
		return false
	end

	local isBack = (leaderRoot.Position - root.Position).Magnitude < Range.rescue

	if isBack or not guard.options.teleport then
		guard.isReturning, guard.returns, guard.fetch = false, 0, nil

		return false
	end

	local isArming = isOnTeam(player, "Criminals") and not plan.first and now - guard.turnedAt < Timing.tripArm

	if isArming and not fetchGun(guard, "Criminals", now) then
		return true
	end

	if now - guard.returnedAt > Timing.tripRetry then
		if guard.returns >= 3 then
			guard.isReturning, guard.returns = false, 0

			return false
		end

		guard.returns += 1
		guard.returnedAt, guard.fetch = now, nil

		cross(guard, leaderRoot.Position + reach(leaderRoot.Position, rightOf(level(leaderRoot.CFrame.LookVector)) * 4))
	end

	return true
end

local function takePost(guard, plan, spot)
	local _, humanoid, root = parts(Players.LocalPlayer)
	local _, _, leaderRoot = parts(guard.leader)

	if not root or not leaderRoot then
		return releasePost(guard)
	end

	local offset, facing = readPost(plan, spot, leaderRoot)
	local post = { offset = reach(leaderRoot.Position, offset), facing = facing }
	local goal = postPoint(leaderRoot, post)
	local away = goal - root.Position
	local isDirect = (away * flat).Magnitude < Range.post and math.abs(away.Y) < 5 and canWalk(root.Position, goal)

	if isDirect then
		guard.post, guard.route, guard.movedFrom, guard.nearGoal, guard.blockedAt = post, nil, nil, nil, nil

		return
	end

	releasePost(guard)

	if plan.first and guard.options.teleport and (away * flat).Magnitude > Range.rescue then
		return cross(guard, goal + Vector3.new(0, humanoid.HipHeight > 0 and 1 or 0.5, 0))
	end

	walk(guard, goal, 2)
end

local function holdPost(guard)
	local post = guard.post
	local _, humanoid, root = parts(Players.LocalPlayer)
	local _, _, leaderRoot = parts(guard.leader)

	if not post or not root or not leaderRoot or guard.isCrossing or humanoid.WalkSpeed < 1 then
		return
	end

	local goal = postPoint(leaderRoot, post)
	local away = ((goal - root.Position) * flat).Magnitude

	sprint(humanoid)

	humanoid.AutoRotate = away > 6

	if away <= 6 and level(root.CFrame.LookVector):Dot(post.facing) < 0.998 then
		root.CFrame = CFrame.lookAt(root.Position, root.Position + post.facing)
	end

	humanoid:MoveTo(away > 0.4 and goal or root.Position)
end

local function topUp(guard, now)
	local player = Players.LocalPlayer
	local character, humanoid = parts(player)

	if guard.toppedAt and now < guard.toppedAt then
		return true
	end

	local tools = listGuns(player)

	tools[#tools + 1] = findGun(player, { "Taser" })

	for _, tool in ipairs(tools) do
		local rounds = roundsIn(tool, character)
		local isShort = rounds < (tool:GetAttribute("MaxAmmo") or 0) and tool:GetAttribute("Behavior") ~= "Sniper"

		if isShort and guard.refilled[tool] ~= rounds then
			guard.refilled[tool] = rounds
			guard.toppedAt = now + (tool:GetAttribute("ReloadTime") or 2) + 0.6

			humanoid:EquipTool(tool)
			task.delay(0.2, function()
				if tool.Parent == player.Character then
					pcall(function()
						ReplicatedStorage.GunRemotes.FuncReload:InvokeServer()
					end)
				end
			end)

			return true
		end
	end

	return false
end

local function readIds(list)
	local ids, order = {}, {}

	for _, userId in ipairs(type(list) == "table" and list or {}) do
		ids[tostring(userId)] = true
		order[#order + 1] = tostring(userId)
	end

	return ids, order
end

local function readPlan(value)
	local facing = type(value) == "table" and value.facing

	if type(facing) ~= "table" or type(facing[1]) ~= "number" or type(facing[2]) ~= "number" then
		return nil
	end

	return {
		facing = facing,
		first = value.first,
		second = value.second,
		count = type(value.count) == "number" and math.clamp(value.count, 0, 24) or 0,
		roles = type(value.roles) == "table" and value.roles or {},
		teams = type(value.teams) == "table" and value.teams or {},
	}
end

local function createHolder(leader, options)
	return {
		leader = leader,
		order = {},
		crew = {},
		targets = {},
		options = options,
		threats = {},
		shots = {},
		roles = {},
		captures = {},
		arming = {},
		kits = {},
	}
end

local function readOrder(guard, order)
	guard.heardAt = os.clock()
	guard.crew, guard.order = readIds(order.crew)
	guard.targets = readIds(order.targets)
	guard.options = readOptions(order.options)

	local plan = readPlan(order.plan)

	if plan then
		guard.plan, guard.plannedFor, guard.roles = plan, os.clock(), plan.roles
	end
end

local function findPlayer(userId)
	return userId and Players:GetPlayerByUserId(tonumber(userId)) or nil
end

local function pickEnemy(guard, plan, role, now)
	local character = parts(Players.LocalPlayer)
	local head = character and character:FindFirstChild("Head")
	local isSpared = {}

	local function isOpen(player)
		local enemy = parts(player)

		return enemy ~= nil
			and mayShoot(player)
			and not enemy:GetAttribute("Arrested")
			and not enemy:FindFirstChildOfClass("ForceField")
			and findOpening(guard, character, enemy, head.Position) ~= nil
	end

	local assigned = findPlayer(role.enemy)

	if not head or not findAnyGun(Players.LocalPlayer) then
		return nil
	end

	if assigned and isOpen(assigned) then
		return assigned
	end

	for _, other in pairs(plan.roles) do
		if other.job == "capture" and other.enemy then
			isSpared[other.enemy] = true
		end
	end

	for _, entry in ipairs(listEnemies(guard, now)) do
		local isLeft = isSpared[entry.userId] and (not entry.isHolding or entry.enemy:GetAttribute("Tased"))

		if not isLeft and isOpen(entry.player) then
			return entry.player
		end
	end
end

local function startGuard(api, order)
	local state = api.plugin.state
	local leader = Players:GetPlayerByUserId(order.leader)

	if not leader or leader == Players.LocalPlayer then
		return
	end

	local guard = state.guard

	if guard and guard.leader == leader then
		return readOrder(guard, order)
	end

	if guard then
		guard.stop()
	end

	guard = createHolder(leader, readOptions(order.options))
	guard.askAt, guard.doorsAt, guard.skipGunsUntil = 0, 0, 0
	guard.tripAt, guard.turnedAt, guard.returnedAt, guard.returns = 0, 0, 0, 0
	guard.ghosts, guard.modifiers, guard.tried, guard.refilled = {}, {}, {}, {}
	guard.isOn = true

	readOrder(guard, order)

	state.guard = guard

	guard.report = function(text)
		if os.clock() - (guard.reportedAt or 0) > 20 then
			guard.reportedAt = os.clock()

			api.link.send({ kind = "report", leader = leader.UserId, text = text })
		end
	end

	local stopWatching, stopPassing = watchDanger(guard), letThrough(guard, false)
	local posting = RunService.Heartbeat:Connect(function()
		holdPost(guard)
	end)

	guard.stop = function()
		guard.isOn = false

		stopWatching()
		stopPassing()
		posting:Disconnect()
		releasePost(guard)
		sitAgain(guard)
		api.player.stopAttack()
		clearDoors(guard)

		if state.guard == guard then
			state.guard = nil
		end

		local _, humanoid, root = parts(Players.LocalPlayer)

		if root then
			humanoid:MoveTo(root.Position)
		end
	end

	local function readCurrentPlan(now)
		if not guard.plan or now - guard.plannedFor > Timing.stale then
			guard.plan, guard.plannedFor = makePlan(guard, now), now - Timing.stale + Timing.plan
		end

		return guard.plan
	end

	local function respawned(character)
		local _, _, root = parts(Players.LocalPlayer)
		local base = criminalBase()
		local isAtBase = root and base and (root.Position - base.Position).Magnitude < Range.behind
		local isNew = character and (guard.lastCharacter or isAtBase)
		local hasTurned = guard.trip ~= nil and isOnTeam(Players.LocalPlayer, "Criminals")

		if hasTurned then
			guard.turnedAt = os.clock()
		end

		if isNew and os.clock() - guard.turnedAt > Timing.progress then
			guard.isStranded = isOnTeam(Players.LocalPlayer, "Criminals") and guard.options.teleport
		end

		guard.lastCharacter = character or guard.lastCharacter
		guard.trip, guard.isReturning, guard.returns = nil, hasTurned and guard.options.teleport, 0
		guard.character, guard.route, guard.fetch, guard.movedFrom = character, nil, nil, nil
		guard.skipGunsUntil, guard.toppedAt, guard.post = 0, nil, nil

		table.clear(guard.tried)
		table.clear(guard.refilled)
	end

	local function relax(now)
		rest(guard, api)

		guard.idleAt = guard.idleAt or now

		if now - guard.idleAt < Timing.calm or topUp(guard, now) then
			return
		end

		local character, humanoid = parts(Players.LocalPlayer)

		if character:FindFirstChildOfClass("Tool") then
			humanoid:UnequipTools()
		end
	end

	local function sendKit(now)
		local guns, missing =
			ownedGuns(Players.LocalPlayer, hasTeam(Players.LocalPlayer) and Players.LocalPlayer.Team.Name)
		local text = guns .. " " .. missing

		if text == guard.kit and now - guard.kitAt < Timing.beat then
			return
		end

		guard.kit, guard.kitAt = text, now

		api.link.send({ kind = "kit", leader = leader.UserId, guns = guns, missing = missing }, leader.Name)
	end

	local function step()
		local now = os.clock()
		local player = Players.LocalPlayer

		if now - guard.heardAt > Timing.lost or not leader.Parent then
			return guard.stop()
		end

		local character = parts(player)

		if character ~= guard.character then
			respawned(character)
		end

		sendKit(now)

		if not character then
			if not hasTeam(player) then
				joinTeam(guard, leader, readCurrentPlan(now), now)
			end

			return rest(guard, api)
		end

		if not isOnTeam(player, "Criminals") then
			guard.isStranded = false
		end

		stand(guard)
		markDoors(guard, player.Team == Teams:FindFirstChild("Guards"), now)

		local plan = readCurrentPlan(now)
		local role = plan.roles[tostring(player.UserId)] or { job = "hold" }
		local isMoved = api.link.guarding() ~= nil
		local suspect = findPlayer(role.enemy)

		if role.job ~= "hold" then
			releasePost(guard)
		end

		local isAway = not isMoved
			and (comeBack(guard, plan, now) or role.job == "hold" and joinTeam(guard, leader, plan, now))

		if isAway then
			releasePost(guard)

			local enemy = pickEnemy(guard, plan, role, now)

			return enemy and fight(guard, api, enemy) or rest(guard, api)
		end

		if guard.options.arrest then
			arrestNearby(guard, function(other)
				return isOutsider(guard, other)
			end)
		end

		if role.job == "capture" and suspect and not isMoved and capture(guard, api, suspect) then
			guard.idleAt = nil

			return
		end

		if role.job == "hunt" and suspect and not isMoved and hunt(guard, api, suspect) then
			guard.idleAt = nil

			return
		end

		local enemy = pickEnemy(guard, plan, role, now)

		if enemy then
			guard.idleAt = nil

			fight(guard, api, enemy)
		elseif role.job == "arm" and not isMoved and not fetchGun(guard, player.Team.Name, now) then
			return rest(guard, api)
		else
			relax(now)
		end

		if isMoved then
			return releasePost(guard)
		end

		takePost(guard, plan, role.spot and arrange(plan.count, plan.second ~= nil, guard.options.formation)[role.spot])
	end

	task.spawn(function()
		while guard.isOn do
			local ok, problem = pcall(step)

			if not ok then
				api.log(problem, "warn")
				guard.stop()
			end

			task.wait(Timing.step)
		end
	end)
end

local function here(api, query)
	local peers = {}

	for _, peer in ipairs(api.link.list()) do
		local isPicked = query == "" or peer.name:lower():sub(1, #query) == query

		if peer.isHere and peer.player and isPicked then
			peers[#peers + 1] = peer
		end
	end

	table.sort(peers, function(a, b)
		return a.userId < b.userId
	end)

	return peers
end

local function stopAura(state)
	local isOn = state.aura ~= nil

	state.aura = nil

	return isOn
end

local function startAura(api)
	local aura = {}

	api.plugin.state.aura = aura

	task.spawn(function()
		local own, readAt = {}, 0

		while api.plugin.state.aura == aura do
			if os.clock() - readAt > Timing.beat then
				own, readAt = {}, os.clock()

				for _, peer in ipairs(here(api, "")) do
					own[tostring(peer.userId)] = true
				end
			end

			arrestNearby(aura, function(player)
				return not own[tostring(player.UserId)]
			end)

			task.wait(Timing.step)
		end
	end)
end

local function readTargets(value)
	local saved = {}

	for userId, name in pairs(type(value) == "table" and value or {}) do
		if type(userId) == "string" and userId:match("^%d+$") and type(name) == "string" then
			saved[userId] = name
		end
	end

	return saved
end

local function keepTarget(api, userId, name)
	local saved = api.plugin.state.saved

	if saved[userId] ~= name then
		saved[userId] = name

		api.storage.set("targets", saved)
	end
end

local function dropTarget(api, userId)
	local state = api.plugin.state
	local target = state.targets[userId]

	if target then
		state.targets[userId] = nil

		if target.mark then
			target.mark:Destroy()
		end

		if state.refresh then
			state.refresh()
		end
	end

	return target ~= nil
end

local function readReach(holder, victim)
	local reach = "none"

	for _, userId in ipairs(holder.order) do
		local player = Players:GetPlayerByUserId(tonumber(userId))

		if player and parts(victim) and mayShoot(victim, player.Team) then
			return "open"
		end

		if player and canHurt(victim, player, true) then
			reach = hasTeam(player) and player.Team.Name == "Guards" and reach ~= "open" and "calm" or "open"
		end
	end

	return reach
end

local function addTarget(api, player, isOnce, isQuiet)
	local state = api.plugin.state
	local userId = tostring(player.UserId)

	dropTarget(api, userId)

	local mark = Instance.new("Highlight")

	mark.FillColor, mark.OutlineColor = Color3.fromRGB(255, 69, 58), Color3.fromRGB(255, 69, 58)
	mark.FillTransparency = 0.7
	mark.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	mark.Adornee = player.Character
	mark.Parent = CoreGui

	state.targets[userId] = { player = player, isOnce = isOnce, mark = mark }

	if not isOnce then
		keepTarget(api, userId, player.Name)
	end

	if isQuiet then
		return
	end

	local reach = state.lead and readReach(state.lead, player)

	if not state.lead then
		api.ui.notify(player.DisplayName, "Marked, turn on bodyguards to attack", "info", 3)
	elseif reach == "none" then
		api.ui.notify(player.DisplayName, "Marked, but all your bodyguards are on the Guards team too", "info", 4)
	elseif reach == "calm" then
		api.ui.notify(player.DisplayName, "Marked, your guards can shoot once they turn hostile", "info", 4)
	else
		api.ui.notify(player.DisplayName, isOnce and "Marked until they go down" or "Marked", "success", 2)
	end

	if state.refresh then
		state.refresh()
	end

	return true
end

local function toggleTarget(api, player, isOnce)
	if not dropTarget(api, tostring(player.UserId)) then
		return addTarget(api, player, isOnce)
	end

	keepTarget(api, tostring(player.UserId), nil)
	api.ui.notify(player.DisplayName, "No longer marked", "info", 2)

	return false
end

local function checkTargets(api)
	for userId, target in pairs(table.clone(api.plugin.state.targets)) do
		local character = parts(target.player)

		if not target.player.Parent then
			dropTarget(api, userId)
		elseif character then
			target.isSeen, target.mark.Adornee = true, character
		elseif target.isSeen then
			target.isSeen = false

			if target.isOnce then
				dropTarget(api, userId)
				api.ui.notify(target.player.DisplayName, "Down", "success", 2)
			end
		end
	end
end

local function playerAt(holder, point)
	local camera = workspace.CurrentCamera
	local ray = camera:ViewportPointToRay(point.X, point.Y)
	local best, bestDistance

	for _, player in ipairs(Players:GetPlayers()) do
		local _, _, root = parts(player)

		if root and isOutsider(holder, player) then
			local depth = math.max((root.Position - ray.Origin):Dot(ray.Direction), 0)
			local away = (ray.Origin + ray.Direction * depth - root.Position).Magnitude
			local screen, isShown = camera:WorldToViewportPoint(root.Position)
			local pixels = (Vector2.new(screen.X, screen.Y) - Vector2.new(point.X, point.Y)).Magnitude
			local isHit = isShown and (away < 3.5 or pixels < Range.click)

			if
				isHit
				and (not bestDistance or depth < bestDistance)
				and canSee(ray.Origin, root.Position, characters())
			then
				best, bestDistance = player, depth
			end
		end
	end

	return best
end

local function watchClicks(api, holder)
	return UserInputService.InputBegan:Connect(function(input, isHandled)
		local isClick = input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
		local character = parts(Players.LocalPlayer)

		if isHandled or not isClick or not api.plugin.state.options.click or not character then
			return
		end

		if character:FindFirstChildOfClass("Tool") then
			return
		end

		local inset = game:GetService("GuiService"):GetGuiInset()
		local player = playerAt(holder, Vector2.new(input.Position.X + inset.X, input.Position.Y + inset.Y))

		if player then
			toggleTarget(api, player, true)
		end
	end)
end

local function dismiss(api)
	local state = api.plugin.state
	local run = state.lead

	state.lead = nil

	if run then
		run.stop()
	end

	api.link.send({ kind = "dismiss", leader = Players.LocalPlayer.UserId })

	if state.refresh then
		state.refresh()
	end

	return run ~= nil
end

local function lead(api, query)
	local state = api.plugin.state
	local peers = here(api, query)

	if #peers == 0 then
		api.ui.notify(
			"Bodyguard",
			query == "" and "None of your other instances are in this server"
				or "No instance called " .. query .. " is in this server",
			"error",
			4
		)

		return false
	end

	if state.guard then
		state.guard.stop()
	end

	dismiss(api)

	local run = createHolder(Players.LocalPlayer, state.options)
	local stopWatching, stopPassing = watchDanger(run), letThrough(run, true)
	local clicks = watchClicks(api, run)

	run.stop = function()
		stopWatching()
		stopPassing()
		clicks:Disconnect()
	end

	state.lead = run

	api.link.share()
	api.ui.notify(
		"Bodyguard",
		#peers == 1 and peers[1].name .. " is guarding you" or #peers .. " instances are guarding you",
		"success",
		3
	)

	if state.refresh then
		state.refresh()
	end

	local crew, readAt, sentAt, sent = {}, -math.huge, -math.huge, nil

	local function step()
		local now = os.clock()

		if now - readAt > Timing.beat then
			crew, readAt = here(api, query), now

			local ids = {}

			for index, peer in ipairs(crew) do
				ids[index] = tostring(peer.userId)
			end

			run.crew, run.order = readIds(ids)
		end

		checkTargets(api)

		local targets = {}

		for userId in pairs(state.targets) do
			targets[#targets + 1] = userId
		end

		table.sort(targets)

		run.options, run.targets = state.options, readIds(targets)

		local plan = makePlan(run, now)
		local text = HttpService:JSONEncode({ plan, targets, run.order, state.options })

		if now - sentAt < (text == sent and Timing.beat or Timing.plan) then
			return
		end

		sent, sentAt = text, now

		for _, peer in ipairs(crew) do
			api.link.send({
				kind = "guard",
				leader = Players.LocalPlayer.UserId,
				crew = run.order,
				targets = targets,
				plan = plan,
				options = state.options,
			}, tostring(peer.name))
		end
	end

	task.spawn(function()
		while state.lead == run do
			local ok, problem = pcall(step)

			if not ok then
				api.log(problem, "warn")
			end

			task.wait(Timing.plan)
		end
	end)

	return true
end

local ShootChoices = {
	{ "Automatic" },
	{ "Guards", { "Guards" } },
	{ "Criminals", { "Criminals" } },
	{ "Inmates", { "Inmates" } },
	{ "Guards and criminals", { "Guards", "Criminals" } },
	{ "Guards and inmates", { "Guards", "Inmates" } },
	{ "Criminals and inmates", { "Criminals", "Inmates" } },
	{ "Everyone", { "Guards", "Criminals", "Inmates" } },
	{ "Attackers only", {} },
}

local function readShootChoice(shoot)
	if not shoot then
		return "Automatic"
	end

	for index = 2, #ShootChoices do
		local teams = ShootChoices[index][2]
		local isSame = #teams == #shoot

		for _, team in ipairs(teams) do
			isSame = isSame and table.find(shoot, team) ~= nil
		end

		if isSame then
			return ShootChoices[index][1]
		end
	end

	return "Automatic"
end

local function readChoice(name, value)
	for _, choice in ipairs(Choices[name]) do
		if choice[1] == value then
			return choice[2]
		end
	end
end

local function saveOptions(api)
	local state = api.plugin.state

	api.storage.set("options", state.options)

	if state.refresh then
		state.refresh()
	end
end

local function isOwn(api, player)
	if player == Players.LocalPlayer then
		return true
	end

	for _, peer in ipairs(api.link.list()) do
		if peer.userId == player.UserId then
			return true
		end
	end

	return false
end

local function openSettings(api)
	local state = api.plugin.state

	api.ui.openWindow("Bodyguard", UDim2.fromOffset(400, 460), function(window)
		local switches, pickers, rows = {}, {}, {}

		window.section("Protection")

		local guarding = window.toggle("Guard me", state.lead ~= nil, function(isOn)
			if not isOn then
				dismiss(api)
			elseif not state.lead and not lead(api, "") then
				state.refresh()
			end
		end)
		local names = {}

		for index, choice in ipairs(ShootChoices) do
			names[index] = choice[1]
		end

		local shooting = window.dropdown("Shoot on sight", names, readShootChoice(state.options.shoot), function(name)
			for _, choice in ipairs(ShootChoices) do
				if choice[1] == name and readShootChoice(state.options.shoot) ~= name then
					state.options.shoot = choice[2]

					saveOptions(api)
				end
			end
		end)

		for _, entry in ipairs({ { "formation", "Formation" }, { "team", "Teams" } }) do
			local name, labels = entry[1], {}

			for index, choice in ipairs(Choices[name]) do
				labels[index] = choice[2]
			end

			pickers[name] = window.dropdown(entry[2], labels, readChoice(name, state.options[name]), function(label)
				for _, choice in ipairs(Choices[name]) do
					if choice[2] == label and state.options[name] ~= choice[1] then
						state.options[name] = choice[1]

						saveOptions(api)
					end
				end
			end)
		end

		for _, entry in ipairs({
			{ "arrest", "Tase and arrest" },
			{ "click", UserInputService.TouchEnabled and "Tap a player to attack" or "Click a player to attack" },
			{ "teleport", "Teleport when stuck" },
			{ "doors", "Walk through doors" },
		}) do
			switches[entry[1]] = window.toggle(entry[2], state.options[entry[1]], function(isOn)
				state.options[entry[1]] = isOn

				saveOptions(api)
			end)
		end

		window.section("Attack these players")

		local function addRow(player)
			local userId = tostring(player.UserId)

			if rows[userId] or isOwn(api, player) then
				return
			end

			rows[userId] = window.toggle(player.DisplayName, state.targets[userId] ~= nil, function(isOn)
				if isOn ~= (state.targets[userId] ~= nil) then
					toggleTarget(api, player, false)
					state.refresh()
				end
			end)
		end

		state.refresh = function()
			guarding.setOn(state.lead ~= nil, true)
			shooting.setSelection(readShootChoice(state.options.shoot), true)

			for name, switch in pairs(switches) do
				switch.setOn(state.options[name], true)
			end

			for name, picker in pairs(pickers) do
				picker.setSelection(readChoice(name, state.options[name]), true)
			end

			for userId, row in pairs(rows) do
				row.setOn(state.targets[userId] ~= nil, true)
			end
		end

		local listed = Players:GetPlayers()

		table.sort(listed, function(a, b)
			return a.DisplayName:lower() < b.DisplayName:lower()
		end)

		for _, player in ipairs(listed) do
			addRow(player)
		end

		api.connect(Players.PlayerAdded, addRow)
		api.connect(Players.PlayerRemoving, function(player)
			local userId = tostring(player.UserId)

			if rows[userId] then
				rows[userId].container:Destroy()
				rows[userId] = nil
			end
		end)
	end)

	state.refresh()
end

local function findTarget(api, query)
	for _, player in ipairs(Players:GetPlayers()) do
		local isNamed = player.Name:lower():sub(1, #query) == query
			or player.DisplayName:lower():sub(1, #query) == query

		if isNamed and not isOwn(api, player) then
			return player
		end
	end
end

local function runTarget(api, args)
	local name, query = (args[1] or ""):lower(), table.concat(args, " ", 2):lower()

	if name == "clear" then
		for userId in pairs(table.clone(api.plugin.state.targets)) do
			dropTarget(api, userId)
		end

		api.plugin.state.saved = {}

		api.storage.set("targets", {})
		api.ui.notify("Bodyguard", "Nobody is marked", "info", 2)

		return true
	end

	if name ~= "target" then
		return false
	end

	local player = query ~= "" and findTarget(api, query)

	if player then
		toggleTarget(api, player, false)
	else
		api.ui.notify("Bodyguard", query == "" and "Add a player's name" or "No player called " .. query, "error", 3)
	end

	return true
end

local function setChoice(api, name, value)
	local state = api.plugin.state
	local title = "Bodyguard " .. name

	if not value then
		api.ui.notify(title, readChoice(name, state.options[name]), "info", 4)
	elseif readChoice(name, value) then
		state.options[name] = value

		saveOptions(api)
		api.ui.notify(title, readChoice(name, value), "success", 4)
	else
		local words = {}

		for index, choice in ipairs(Choices[name]) do
			words[index] = choice[1]
		end

		api.ui.notify("Bodyguard", "Use " .. table.concat(words, ", "), "error", 4)
	end

	return true
end

local function setOption(api, args)
	local state = api.plugin.state
	local name = (args[1] or ""):lower()
	local words = {}

	for word in table.concat(args, " ", 2):lower():gmatch("[^%s,]+") do
		words[#words + 1] = word
	end

	if Choices[name] then
		return setChoice(api, name, words[1])
	end

	if name ~= "shoot" and not OptionNames[name] then
		return false
	end

	if #words == 0 then
		local text = name == "shoot" and describeShoot(state.options.shoot) or state.options[name] and "On" or "Off"

		api.ui.notify("Bodyguard " .. name, text, "info", 4)

		return true
	end

	if name ~= "shoot" then
		if words[1] ~= "on" and words[1] ~= "off" then
			api.ui.notify("Bodyguard", "Use bodyguard " .. name .. " on or off", "error", 4)

			return true
		end

		state.options[name] = words[1] == "on"
	elseif words[1] == "default" then
		state.options.shoot = nil
	elseif words[1] == "attackers" then
		state.options.shoot = {}
	elseif words[1] == "all" then
		state.options.shoot = { "Guards", "Criminals", "Inmates" }
	else
		local shoot = {}

		for _, word in ipairs(words) do
			if not ShootWords[word] then
				api.ui.notify("Bodyguard", "Use guards, criminals, inmates, all, attackers or default", "error", 4)

				return true
			end

			shoot[#shoot + 1] = ShootWords[word]
		end

		state.options.shoot = shoot
	end

	saveOptions(api)
	api.ui.notify(
		"Bodyguard " .. name,
		name == "shoot" and describeShoot(state.options.shoot) or state.options[name] and "On" or "Off",
		"success",
		4
	)

	return true
end

return {
	name = "Prison Life Bodyguard",
	author = "morefein",
	version = "2.3.0",
	description = "Your other instances get guns, form a wall around you, and shoot, tase or arrest anyone who threatens you or that you mark.",
	createdWith = "Fein",
	games = 73885730,
	permissions = { "command_execution", "ui_creation", "player_data", "teleportation", "storage_access" },
	onLoad = function(api)
		api.plugin.state.options = readOptions(api.storage.get("options"))
		api.plugin.state.targets = {}
		api.plugin.state.saved = readTargets(api.storage.get("targets"))

		local function remark(player)
			if api.plugin.state.saved[tostring(player.UserId)] and not isOwn(api, player) then
				addTarget(api, player, false, true)
			end
		end

		for _, player in ipairs(Players:GetPlayers()) do
			remark(player)
		end

		api.connect(Players.PlayerAdded, remark)

		api.commands.add({
			name = "bodyguard",
			aliases = { "guardme" },
			description = "Have your other instances guard you, or stop them",
			usage = "bodyguard [name | off | settings | target <player> | clear | shoot <teams> | formation <front | split> | team <mix | mine | stay> | arrest, teleport, doors or click <on | off>]",
			run = function(args)
				local query = (args[1] or ""):lower()

				if query == "settings" or query == "config" then
					return openSettings(api)
				end

				if setOption(api, args) or runTarget(api, args) then
					return
				end

				if query == "off" or (query == "" and api.plugin.state.lead) then
					dismiss(api)

					return api.ui.notify("Bodyguard", "Off", "info", 2)
				end

				lead(api, query)
			end,
		})
		api.commands.add({
			name = "arrestaura",
			aliases = { "autoarrest" },
			description = "Arrest anyone near you the game lets a guard arrest",
			usage = "arrestaura [off]",
			run = function(args)
				local state = api.plugin.state
				local wasOn = stopAura(state)

				if wasOn or (args[1] or ""):lower() == "off" then
					return api.ui.notify("Arrest aura", "Off", "info", 2)
				end

				startAura(api)

				local team = Players.LocalPlayer.Team
				local isGuard = team ~= nil and team.Name == "Guards"

				api.ui.notify(
					"Arrest aura",
					isGuard and "On" or "Starts when you join Guards",
					isGuard and "success" or "info",
					3
				)
			end,
		})
		api.events.on("link_message", function(message)
			local data = type(message.data) == "table" and message.data or {}
			local me = Players.LocalPlayer

			if data.kind == "guard" and data.leader == message.userId and type(data.crew) == "table" then
				if not api.plugin.state.lead then
					startGuard(api, data)
				end
			elseif data.kind == "dismiss" then
				local guard = api.plugin.state.guard

				if guard and guard.leader.UserId == message.userId then
					guard.stop()
				end
			elseif data.kind == "kit" and type(data.guns) == "number" and type(data.missing) == "number" then
				local run = api.plugin.state.lead

				if run and data.leader == me.UserId then
					run.kits[tostring(message.userId)] = { guns = data.guns, missing = data.missing, at = os.clock() }
				end
			elseif data.kind == "report" and data.leader == me.UserId and api.plugin.state.lead then
				api.ui.notify(message.name, tostring(data.text):sub(1, 80), "warning", 4)
			end
		end)
	end,
	onUnload = function(api)
		stopAura(api.plugin.state)

		api.plugin.state.refresh = nil

		for userId in pairs(table.clone(api.plugin.state.targets or {})) do
			dropTarget(api, userId)
		end

		dismiss(api)

		if api.plugin.state.guard then
			api.plugin.state.guard.stop()
		end
	end,
}
