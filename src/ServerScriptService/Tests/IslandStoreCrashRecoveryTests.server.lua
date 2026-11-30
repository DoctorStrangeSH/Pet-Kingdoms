--!strict
-- Studio-only simulation of DataStore UpdateAsync crash/acknowledgement boundaries.
-- Uses the exact pure transform called by IslandStore.save; no live DataStore access.

local RunService = game:GetService("RunService")
if not RunService:IsStudio() then return end

local services = script.Parent.Parent:WaitForChild("Services")
local Fencing = require(services:WaitForChild("IslandStoreConcurrencyData"))

local function expect(name: string, condition: boolean)
	assert(condition, name .. " failed")
	print("[PetKingdoms Test] PASS:", name)
end

local function makeProfile(revision: number, wood: number)
	return {
		ownerUserId = 987654321,
		sessionGeneration = 12,
		revision = revision,
		resources = { wood = wood, stone = 8, gold = 3, gems = 1 },
		buildings = {
			{ instanceId = "house-crash-test", buildingId = "pet_house", x = 4, z = 7, rotation = 90 },
		},
		buildingOperations = {
			{
				requestId = "request-crash-test",
				fingerprint = "place|pet_house|4|7|90",
				action = "PLACE",
				result = { instanceId = "house-crash-test", x = 4, z = 7, rotation = 90 },
			},
		},
	}
end

local original = makeProfile(20, 15)
local snapshot = makeProfile(21, 12)

-- Case A: the request fails before DataStore applies the transform.
-- The old durable value remains, so retry must write the same snapshot once.
local persistedBeforeCommit = table.clone(original)
local firstAttemptOk = pcall(function()
	error("simulated transport failure before UpdateAsync commit")
end)
expect("failure before commit does not mutate the durable profile",
	not firstAttemptOk and persistedBeforeCommit.revision == 20
		and persistedBeforeCommit.resources.wood == 15)

local retryValue, retryDisposition = Fencing.applySaveSnapshot(persistedBeforeCommit, snapshot)
expect("retry after pre-commit failure writes the pending revision",
	retryDisposition == "WRITE" and retryValue == snapshot
		and retryValue.revision == 21 and retryValue.resources.wood == 12)

-- Case B: DataStore commits the transform, but the server loses the response.
-- The next attempt must detect the already durable revision, not charge/write again.
local persistedAfterLostAck = table.clone(original)
local firstDisposition = "NOT_CALLED"
local firstAttempt = pcall(function()
	local nextValue
	nextValue, firstDisposition = Fencing.applySaveSnapshot(persistedAfterLostAck, snapshot)
	persistedAfterLostAck = nextValue
	error("simulated server crash after DataStore commit but before acknowledgement")
end)
expect("lost acknowledgement is simulated after the snapshot is committed",
	not firstAttempt and firstDisposition == "WRITE"
		and persistedAfterLostAck.revision == 21
		and persistedAfterLostAck.resources.wood == 12)

local retryDispositionAfterCommit = "NOT_CALLED"
local retryAfterCommit, retryAfterCommitOk = pcall(function()
	local nextValue
	nextValue, retryDispositionAfterCommit = Fencing.applySaveSnapshot(persistedAfterLostAck, snapshot)
	persistedAfterLostAck = nextValue
end)
expect("retry after lost acknowledgement is acknowledged as already durable",
	retryAfterCommitOk and retryDispositionAfterCommit == "ALREADY_DURABLE"
		and persistedAfterLostAck.revision == 21
		and persistedAfterLostAck.resources.wood == 12)

expect("building receipt and resource wallet survive the lost-ack retry exactly once",
	#persistedAfterLostAck.buildingOperations == 1
		and persistedAfterLostAck.buildingOperations[1].requestId == "request-crash-test"
		and persistedAfterLostAck.resources.wood == 12)

-- Case C: a newer revision has already landed before an older server retries.
local newerSnapshot = makeProfile(22, 10)
local newerPersisted = newerSnapshot
local olderRetry, olderDisposition = Fencing.applySaveSnapshot(newerPersisted, snapshot)
expect("older retry cannot overwrite a newer durable profile",
	olderDisposition == "ALREADY_DURABLE" and olderRetry.revision == 22
		and olderRetry.resources.wood == 10)

-- Case D: the old server returns after a new server has claimed a generation.
local replacementServerProfile = makeProfile(22, 10)
replacementServerProfile.sessionGeneration = 13
local staleResult, staleDisposition = Fencing.applySaveSnapshot(replacementServerProfile, snapshot)
expect("crashed old server cannot overwrite the replacement server generation",
	staleDisposition == "STALE_SESSION" and staleResult.sessionGeneration == 13
		and staleResult.revision == 22)

print("[PetKingdoms Test] IslandStoreCrashRecoveryTests completed.")
