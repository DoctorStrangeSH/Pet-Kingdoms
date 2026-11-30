--!strict
-- Pure lease transition rules used by MemoryStore UpdateAsync transforms.
-- No service calls here: transitions are deterministic and Studio-testable.

local IslandLeaseData = {}

local function isFiniteNumber(value: any): boolean
	return type(value) == "number"
		and value == value
		and value ~= math.huge
		and value ~= -math.huge
end

local function isValidTiming(now: any, ttlSeconds: any): boolean
	return isFiniteNumber(now)
		and now >= 0
		and now == math.floor(now)
		and isFiniteNumber(ttlSeconds)
		and ttlSeconds > 0
		and ttlSeconds == math.floor(ttlSeconds)
end

function IslandLeaseData.acquire(current: any, token: string, now: number, ttlSeconds: number): (any?, string)
	if type(token) ~= "string" or token == "" or not isValidTiming(now, ttlSeconds) then
		return nil, "INVALID_LEASE_REQUEST"
	end

	if type(current) == "table"
		and current.token ~= token
		and current.released ~= true
		and isFiniteNumber(current.expiresAt)
		and current.expiresAt > now
	then
		return nil, "LEASE_HELD_BY_ANOTHER_SERVER"
	end

	return {
		token = token,
		expiresAt = now + ttlSeconds,
		released = false,
	}, "ACQUIRED"
end

function IslandLeaseData.renew(current: any, token: string, now: number, ttlSeconds: number): (any?, string)
	if type(token) ~= "string" or token == "" or not isValidTiming(now, ttlSeconds) then
		return nil, "INVALID_LEASE_REQUEST"
	end

	if type(current) ~= "table" or current.token ~= token
		or current.released == true
		or not isFiniteNumber(current.expiresAt)
		or current.expiresAt <= now
	then
		return nil, "LEASE_LOST"
	end

	return {
		token = token,
		expiresAt = now + ttlSeconds,
		released = false,
	}, "RENEWED"
end

function IslandLeaseData.release(current: any, token: string, now: number): (any?, string)
	if type(token) ~= "string" or token == "" or not isFiniteNumber(now)
		or now < 0 or now ~= math.floor(now)
	then
		return nil, "INVALID_LEASE_REQUEST"
	end
	if type(current) ~= "table" or current.token ~= token then
		return nil, "LEASE_NOT_OWNED"
	end

	return {
		token = token,
		expiresAt = now,
		released = true,
	}, "RELEASED"
end

return IslandLeaseData
