--[[
	Author: morefeinn
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Teams = game:GetService("Teams")
local CollectionService = game:GetService("CollectionService")
local PathfindingService = game:GetService("PathfindingService")
local RunService = game:GetService("RunService")

local Timing = {
	step = 0.1,
	beat = 2,
	lost = 8,
	teamRetry = 6,
	gunRetry = 15,
	repath = 1.2,
	stuck = 1.5,
	threat = 15,
	shot = 0.6,
	arrest = 7.2,
	punch = 0.65,
	blocked = 3,
	seize = 1.5,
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
	shoot = 250,
	sight = 200,
	slot = 5,
	arrest = 7.2,
	taser = 35,
	chase = 35,
	leash = 60,
	punch = 4,
	glide = 45,
	behind = 150,
}
local Speed = { walk = 16, sprint = 24, glide = 60 }
local GunNames = {
	Guards = { "M4A1", "MP5", "Remington 870" },
	Criminals = { "FAL", "AK-47", "Remington 870" },
	Inmates = { "MP5", "Remington 870" },
}
local Paid = { M4A1 = true, FAL = true }
local Sidearms = { "M9" }
local Spots =
	{ Vector3.new(-5, 0, -1), Vector3.new(5, 0, -1), Vector3.new(0, 0, 6), Vector3.new(-5, 0, 6), Vector3.new(5, 0, 6) }

local SightTargets = { Inmates = { "Guards", "Criminals" }, Criminals = { "Guards" }, Guards = {} }
local ShootWords = { guards = "Guards", criminals = "Criminals", inmates = "Inmates" }
local OptionNames = { arrest = true, teleport = true, doors = true }

local flat = Vector3.new(1, 0, 1)

local function readOptions(value)
	local saved = type(value) == "table" and value or {}
	local options = {}

	for name in pairs(OptionNames) do
		options[name] = saved[name] ~= false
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
		return "Inmates shoot guards and criminals, criminals shoot guards"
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

local function canSee(from, target, ignored, isSolidOnly)
	local params = RaycastParams.new()

	params.RespectCanCollide = isSolidOnly == true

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

local function joinTeam(guard, leader, now)
	local team, own = leader.Team, Players.LocalPlayer.Team

	if not team or team.Name == "Neutral" then
		return false
	end

	if team == own then
		return true
	end

	if team.Name == "Criminals" and own and own.Name == "Inmates" then
		local goal = criminalBase()

		if goal then
			walk(guard, goal.Position + Vector3.new(0, 4, 0), 2)
		end

		return false
	end

	if now - guard.askedAt < Timing.teamRetry then
		return false
	end

	guard.askedAt = now

	local wanted = team.Name == "Guards" and team or Teams:FindFirstChild("Inmates")

	if wanted == own then
		return false
	end

	task.spawn(function()
		if not requestTeam(wanted) then
			guard.report("Can't join " .. wanted.Name .. " yet, the teams are unbalanced")
		end
	end)

	return false
end

local function fetchGun(guard, team, now)
	local player = Players.LocalPlayer
	local _, _, root = parts(player)
	local names = GunNames[team] or GunNames.Inmates

	if not root or findGun(player, names) then
		guard.fetch = nil

		return true
	end

	if now < guard.skipGunsUntil then
		return true
	end

	local fetch = guard.fetch

	if not fetch then
		local tried = guard.tried
		local pad

		for _, name in ipairs(names) do
			pad = not Paid[name] and not tried[name] and findPad(name, root.Position, team)

			if pad then
				fetch = { name = name, position = pad:GetPivot().Position, startedAt = now }

				break
			end
		end

		if not fetch then
			table.clear(tried)

			guard.skipGunsUntil = now + Timing.gunRetry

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

local function mayShoot(player)
	local own, team = Players.LocalPlayer.Team, player.Team

	if not own or own == team then
		return false
	end

	if own.Name ~= "Guards" then
		return true
	end

	return team ~= nil and (team.Name == "Criminals" or player.Character:GetAttribute("Hostile") == true)
end

local function arrestState(player)
	local character = parts(player)
	local team = player.Team and player.Team.Name

	if
		not character
		or character:FindFirstChildOfClass("ForceField")
		or character:GetAttribute("Arrested")
		or not Players.LocalPlayer.Team
		or Players.LocalPlayer.Team.Name ~= "Guards"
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
		if player ~= Players.LocalPlayer and isAllowed(player) and arrestState(player) == "ready" then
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

local function watchHealth(guard, player)
	local watched = {}

	return function()
		local _, humanoid, root = parts(player)

		if not humanoid then
			watched.humanoid = nil

			return
		end

		if watched.humanoid == humanoid and humanoid.Health < watched.health - 0.5 then
			blame(guard, player, root.Position)
		end

		watched.humanoid, watched.health = humanoid, humanoid.Health
	end
end

local function holdsWeapon(player)
	local tool = player.Character and player.Character:FindFirstChildOfClass("Tool")

	return tool ~= nil and tool:GetAttribute("FireRate") ~= nil and tool.Name ~= "Taser"
end

local function pickThreat(guard, now)
	local _, _, root = parts(guard.leader)
	local best, bestDistance

	for player, at in pairs(guard.threats) do
		local enemy, _, enemyRoot = parts(player)
		local isArrested = enemy and enemy:GetAttribute("Arrested")

		if
			isArrested
			or not player.Parent
			or not enemyRoot
			or now - at > Timing.threat
			or not isOutsider(guard, player)
		then
			guard.threats[player] = nil
		elseif root then
			local distance = (enemyRoot.Position - root.Position).Magnitude

			local isNear = distance < Range.leash or (distance < Range.shoot and holdsWeapon(player))

			if isNear and (not bestDistance or distance < bestDistance) then
				best, bestDistance = player, distance
			end
		end
	end

	return best
end

local function findOpening(character, enemy, from)
	for _, name in ipairs({ "Torso", "UpperTorso", "Head", "Right Leg", "Left Leg" }) do
		local part = enemy:FindFirstChild(name)

		if part and canSee(from, part.Position, { character, enemy }) then
			return part, true
		end
	end

	local body = enemy:FindFirstChild("HumanoidRootPart")
	local ignored = { enemy }

	for _, player in ipairs(Players:GetPlayers()) do
		if player.Team == Players.LocalPlayer.Team then
			ignored[#ignored + 1] = player.Character
		end
	end

	if body and canSee(from, body.Position, ignored) then
		return body, false
	end
end

local function pickSighted(guard)
	local player = Players.LocalPlayer
	local character, _, root = parts(player)
	local head = character and character:FindFirstChild("Head")
	local own = player.Team
	local targets = guard.options.shoot or (own and SightTargets[own.Name]) or {}
	local found = {}

	if not root or not head then
		return nil
	end

	for _, other in ipairs(Players:GetPlayers()) do
		local enemy, _, enemyRoot = parts(other)
		local distance = enemyRoot and (enemyRoot.Position - root.Position).Magnitude

		if
			distance
			and distance < Range.sight
			and other.Team
			and table.find(targets, other.Team.Name)
			and isOutsider(guard, other)
			and mayShoot(other)
			and not enemy:GetAttribute("Arrested")
			and not enemy:FindFirstChildOfClass("ForceField")
		then
			found[#found + 1] = { player = other, enemy = enemy, distance = distance }
		end
	end

	table.sort(found, function(a, b)
		return a.distance < b.distance
	end)

	for _, entry in ipairs(found) do
		if findOpening(character, entry.enemy, head.Position) then
			return entry.player
		end
	end
end

local function shootAt(api, humanoid, character, gun, body)
	if gun.Parent ~= character then
		humanoid:EquipTool(gun)

		return
	end

	local isReloading = (gun:GetAttribute("Local_ReloadSession") or 0) ~= 0
	local isEmpty = (gun:GetAttribute("Local_CurrentAmmo") or 1) <= 0
	local interval = (gun:GetAttribute("FireRate") or 0.2) + 0.05

	if isReloading then
		api.player.stopAttack()
	elseif isEmpty then
		api.player.attack(body, 0.5)
	else
		api.player.attack(body, gun:GetAttribute("AutoFire") ~= true and interval or nil)
	end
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

local function pickSuspect(guard, threat)
	if os.clock() - (guard.arrestedAt or -math.huge) < Timing.arrest then
		return nil
	end

	local function isGivenUp(player)
		return os.clock() < (guard.givenUp[player] or 0)
	end

	if threat then
		local isOpen = not holdsWeapon(threat) and not isGivenUp(threat) and arrestState(threat) ~= nil

		return isOpen and threat or nil
	end

	local _, _, leaderRoot = parts(guard.leader)
	local best, bestDistance

	for _, player in ipairs(Players:GetPlayers()) do
		local character, _, root = parts(player)

		if root and leaderRoot and isOutsider(guard, player) and not isGivenUp(player) and arrestState(player) then
			local isHostile = player.Team.Name == "Criminals" or character:GetAttribute("Hostile")
			local distance = (root.Position - leaderRoot.Position).Magnitude

			if isHostile and distance < Range.chase and (not bestDistance or distance < bestDistance) then
				best, bestDistance = player, distance
			end
		end
	end

	return best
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

local function seize(guard, api, suspect)
	local character, humanoid, root = parts(Players.LocalPlayer)
	local enemy, _, enemyRoot = parts(suspect)
	local state = arrestState(suspect)

	if not root or not enemyRoot or not state then
		return false
	end

	local taser = state == "taser" and findGun(Players.LocalPlayer, { "Taser" })

	if state == "taser" and not taser then
		return false
	end

	local now = os.clock()

	if guard.suspect ~= suspect then
		guard.suspect, guard.suspectedAt = suspect, now
	end

	if now - guard.suspectedAt > (guard.threats[suspect] and state == "taser" and Timing.seize or Timing.chase) then
		guard.suspect, guard.givenUp[suspect] = nil, now + Timing.release

		return false
	end

	if state == "ready" then
		api.player.stopAttack()

		if not arrest(guard, suspect) then
			walk(guard, enemyRoot.Position, 3)
		end

		return true
	end

	local head = character:FindFirstChild("Head")
	local body, isClear = nil, false

	if head then
		body, isClear = findOpening(character, enemy, head.Position)
	end

	if body and isClear and (enemyRoot.Position - root.Position).Magnitude < Range.taser then
		shootAt(api, humanoid, character, taser, body)
	else
		api.player.stopAttack()
	end

	walk(guard, not isClear and flankPoint(guard, suspect) or enemyRoot.Position, 5)

	return true
end

local function fight(guard, api, threat)
	local player = Players.LocalPlayer
	local character, humanoid = parts(player)
	local enemy = threat and threat.Character
	local team = player.Team and player.Team.Name
	local gun = character and enemy and (findGun(player, GunNames[team] or {}) or findGun(player, Sidearms))
	local head = character and character:FindFirstChild("Head")
	local body, isClear

	if threat and not mayShoot(threat) then
		api.player.stopAttack()

		return true
	end

	if gun and head then
		body, isClear = findOpening(character, enemy, head.Position)
	end

	if not body then
		api.player.stopAttack()

		return gun == nil
	end

	if guard.threats[threat] then
		guard.threats[threat] = os.clock()
	end

	shootAt(api, humanoid, character, gun, body)

	return isClear
end

local function reach(from, target)
	local params = RaycastParams.new()

	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = characters()

	local offset = target - from
	local hit = workspace:Raycast(from, offset, params)

	return hit and from + offset.Unit * math.max(hit.Distance - 2, 0) or target
end

local function standPoint(guard, threat)
	local _, _, root = parts(guard.leader)

	if not root then
		return nil
	end

	local frame = root.CFrame
	local _, _, enemyRoot = parts(threat)

	if enemyRoot then
		local direction = (enemyRoot.Position - root.Position) * flat

		if direction.Magnitude > 1 then
			local shift = (guard.slot - (guard.count + 1) / 2) * 3.5

			local line = CFrame.lookAt(root.Position, root.Position + direction)

			return reach(root.Position, (line * CFrame.new(shift, 0, -Range.slot)).Position)
		end
	end

	return reach(root.Position, (frame * CFrame.new(Spots[(guard.slot - 1) % #Spots + 1])).Position)
end

local function readCrew(order)
	local crew = {}

	for _, userId in ipairs(type(order.crew) == "table" and order.crew or {}) do
		crew[tostring(userId)] = true
	end

	return crew
end

local function startGuard(api, order)
	local state = api.plugin.state
	local leader = Players:GetPlayerByUserId(order.leader)

	if not leader or leader == Players.LocalPlayer then
		return
	end

	local guard = state.guard

	if guard and guard.leader == leader then
		guard.heardAt, guard.slot, guard.count, guard.crew = os.clock(), order.slot, order.count, readCrew(order)
		guard.options = readOptions(order.options)

		return
	end

	if guard then
		guard.stop()
	end

	guard = {
		leader = leader,
		slot = order.slot,
		count = order.count,
		crew = readCrew(order),
		options = readOptions(order.options),
		heardAt = os.clock(),
		askedAt = 0,
		doorsAt = 0,
		ghosts = {},
		skipGunsUntil = 0,
		threats = {},
		givenUp = {},
		shots = {},
		tried = {},
		modifiers = {},
		isOn = true,
	}
	state.guard = guard

	guard.report = function(text)
		if os.clock() - (guard.reportedAt or 0) > 20 then
			guard.reportedAt = os.clock()

			api.link.send({ kind = "report", leader = leader.UserId, text = text })
		end
	end

	local shots = ReplicatedStorage.GunRemotes.ReplicateEvent.OnClientEvent:Connect(function(bullets)
		for _, bullet in ipairs(type(bullets) == "table" and bullets or {}) do
			if type(bullet) == "table" and typeof(bullet[1]) == "Vector3" and typeof(bullet[2]) == "Vector3" then
				guard.shots[#guard.shots + 1] = { from = bullet[1], to = bullet[2], at = os.clock() }
			end
		end

		while #guard.shots > 60 do
			table.remove(guard.shots, 1)
		end
	end)
	local checks = { watchHealth(guard, leader), watchHealth(guard, Players.LocalPlayer) }
	local health = RunService.Heartbeat:Connect(function()
		for _, check in ipairs(checks) do
			check()
		end
	end)

	guard.stop = function()
		guard.isOn = false

		shots:Disconnect()
		health:Disconnect()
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

	local function step()
		local now = os.clock()
		local player = Players.LocalPlayer

		if now - guard.heardAt > Timing.lost or not leader.Parent then
			return guard.stop()
		end

		local character = parts(player)

		if character ~= guard.character then
			guard.character, guard.route, guard.fetch, guard.movedFrom = character, nil, nil, nil

			table.clear(guard.tried)

			guard.skipGunsUntil = 0
		end

		if not character then
			return api.player.stopAttack()
		end

		markDoors(guard, player.Team == Teams:FindFirstChild("Guards"), now)

		local threat = pickThreat(guard, now)

		if not joinTeam(guard, leader, now) then
			return api.player.stopAttack()
		end

		if guard.options.arrest then
			arrestNearby(guard, function(other)
				return isOutsider(guard, other)
			end)

			local suspect = pickSuspect(guard, threat)

			if suspect and seize(guard, api, suspect) then
				return
			end
		end

		if not threat and not fetchGun(guard, player.Team.Name, now) then
			return api.player.stopAttack()
		end

		threat = threat or pickSighted(guard)

		local canShoot = fight(guard, api, threat)

		if api.link.guarding() then
			return
		end

		if threat and threat.Team == player.Team then
			local _, _, enemyRoot = parts(threat)

			punch(guard, threat)

			if enemyRoot then
				walk(guard, enemyRoot.Position, 2)
			end

			return
		end

		local _, _, leaderRoot = parts(leader)
		local _, _, enemyRoot = parts(threat)
		local isNear = guard.threats[threat]
			and leaderRoot
			and enemyRoot
			and (leaderRoot.Position - enemyRoot.Position).Magnitude < Range.leash

		if not threat then
			local tool = character:FindFirstChildOfClass("Tool")

			guard.idleAt = guard.idleAt or now

			if tool and now - guard.idleAt > 2 then
				select(2, parts(player)):UnequipTools()
			end
		else
			guard.idleAt = nil
		end

		local point = isNear and not canShoot and flankPoint(guard, threat) or standPoint(guard, threat)

		if point then
			walk(guard, point, 2)
		end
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

local function dismiss(api)
	local state = api.plugin.state
	local isLeading = state.lead ~= nil

	state.lead = nil

	api.link.send({ kind = "dismiss", leader = Players.LocalPlayer.UserId })

	return isLeading
end

local function lead(api, query)
	local state = api.plugin.state
	local peers = here(api, query)

	if #peers == 0 then
		return api.ui.notify(
			"Bodyguard",
			query == "" and "None of your other instances are in this server"
				or "No instance called " .. query .. " is in this server",
			"error",
			4
		)
	end

	if state.guard then
		state.guard.stop()
	end

	dismiss(api)

	local run = {}

	state.lead = run

	api.link.share()
	api.ui.notify(
		"Bodyguard",
		#peers == 1 and peers[1].name .. " is guarding you" or #peers .. " instances are guarding you",
		"success",
		3
	)

	task.spawn(function()
		while state.lead == run do
			local crew, names = here(api, query), {}

			for slot, peer in ipairs(crew) do
				names[slot] = tostring(peer.userId)
			end

			for slot, peer in ipairs(crew) do
				api.link.send({
					kind = "guard",
					leader = Players.LocalPlayer.UserId,
					slot = slot,
					count = #crew,
					crew = names,
					options = state.options,
				}, tostring(peer.name))
			end

			task.wait(Timing.beat)
		end
	end)
end

local function setOption(api, args)
	local state = api.plugin.state
	local name = (args[1] or ""):lower()
	local words = {}

	for word in table.concat(args, " ", 2):lower():gmatch("[^%s,]+") do
		words[#words + 1] = word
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

	api.storage.set("options", state.options)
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
	version = "1.0.0",
	description = "Your other instances join your team, get guns, follow you, and shoot or arrest attackers. As inmates they also shoot guards and criminals on sight, as criminals guards.",
	createdWith = "Fein",
	games = 73885730,
	permissions = { "command_execution", "ui_creation", "player_data", "teleportation", "storage_access" },
	onLoad = function(api)
		api.plugin.state.options = readOptions(api.storage.get("options"))

		api.commands.add({
			name = "bodyguard",
			aliases = { "guardme" },
			description = "Have your other instances guard you, or stop them",
			usage = "bodyguard [name | off | shoot <teams> | arrest, teleport or doors <on | off>]",
			run = function(args)
				local query = (args[1] or ""):lower()

				if setOption(api, args) then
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

			if
				data.kind == "guard"
				and data.leader == message.userId
				and type(data.slot) == "number"
				and type(data.count) == "number"
			then
				if not api.plugin.state.lead then
					startGuard(api, data)
				end
			elseif data.kind == "dismiss" then
				local guard = api.plugin.state.guard

				if guard and guard.leader.UserId == message.userId then
					guard.stop()
				end
			elseif data.kind == "report" and data.leader == me.UserId and api.plugin.state.lead then
				api.ui.notify(message.name, tostring(data.text):sub(1, 80), "warning", 4)
			end
		end)
	end,
	onUnload = function(api)
		stopAura(api.plugin.state)
		dismiss(api)

		if api.plugin.state.guard then
			api.plugin.state.guard.stop()
		end
	end,
}
