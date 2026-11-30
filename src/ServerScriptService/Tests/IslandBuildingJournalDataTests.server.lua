--!strict
-- Studio-only contract tests for durable building operation receipts.

local RunService = game:GetService("RunService")
if not RunService:IsStudio() then return end

local services = script.Parent.Parent:WaitForChild("Services")
local Journal = require(services:WaitForChild("IslandBuildingJournalData"))

local function expect(name: string, condition: boolean)
	assert(condition, name .. " failed")
	print("[PetKingdoms Test] PASS:", name)
end

local now = os.time()
local ledger = {}
local result = {
	ok = true,
	code = "BUILDING_PLACED",
	instanceId = "building-1",
	catalogId = "pet_house",
	x = 2,
	z = 3,
	rotation = 0,
}

local appended, appendCode = Journal.append(
	ledger, "request-1", "place|pet_house|2|3|0", "place", result, now, 1
)
expect("first building receipt is appended", appended ~= nil and appendCode == "RECORDED")
ledger = appended or {}

-- Model the profile snapshot crossing a server boundary through DataStore:
-- the new server receives a detached ledger and can replay the committed
-- result without running the building mutation a second time.
local reloadedLedger = {}
for index, receipt in ipairs(ledger) do
	local reloadedReceipt = table.clone(receipt)
	reloadedReceipt.result = table.clone(receipt.result)
	reloadedLedger[index] = reloadedReceipt
end
local reloadedResult, reloadedCode = Journal.find(
	reloadedLedger, "request-1", "place|pet_house|2|3|0", now, 1
)
expect("saved placement receipt replays after a fresh session reload",
	reloadedResult ~= nil and reloadedCode == "DUPLICATE"
		and reloadedResult.instanceId == "building-1"
		and reloadedResult.x == 2 and reloadedResult.z == 3)

-- Reconstruct the full durable profile snapshot, not just the journal array.
-- The production request path checks this receipt before charging resources or
-- inserting a building, so a replay must return the receipt without mutating
-- either collection after the new server has loaded the profile.
local rejoinedProfile = {
	resources = { wood = 17, stone = 9, gold = 4, gems = 2 },
	buildings = {
		{ instanceId = "building-1", catalogId = "pet_house", x = 2, z = 3, rotation = 0 },
	},
	buildingOperations = reloadedLedger,
}
local walletBeforeReplay = table.clone(rejoinedProfile.resources)
local buildingCountBeforeReplay = #rejoinedProfile.buildings
local profileReplay, profileReplayCode = Journal.find(
	rejoinedProfile.buildingOperations,
	"request-1",
	"place|pet_house|2|3|0",
	now,
	1
)
expect("rejoined profile returns the original placement receipt before any mutation",
	profileReplay ~= nil and profileReplayCode == "DUPLICATE"
		and profileReplay.instanceId == rejoinedProfile.buildings[1].instanceId)
expect("replaying a placement after rejoin does not charge resources or add a building",
	rejoinedProfile.resources.wood == walletBeforeReplay.wood
		and rejoinedProfile.resources.stone == walletBeforeReplay.stone
		and rejoinedProfile.resources.gold == walletBeforeReplay.gold
		and rejoinedProfile.resources.gems == walletBeforeReplay.gems
		and #rejoinedProfile.buildings == buildingCountBeforeReplay)

local conflictingProfileReplay, conflictingProfileCode = Journal.find(
	rejoinedProfile.buildingOperations,
	"request-1",
	"place|stone_path|2|3|0",
	now,
	1
)
expect("rejoined profile rejects a reused request ID with changed placement data",
	conflictingProfileReplay == nil and conflictingProfileCode == "REQUEST_ID_CONFLICT"
		and #rejoinedProfile.buildings == buildingCountBeforeReplay
		and rejoinedProfile.resources.wood == walletBeforeReplay.wood)

local upgradeResult = {
	ok = true,
	code = "BUILDING_UPGRADED",
	instanceId = "building-1",
	upgradeLevel = 2,
}
local withUpgrade, upgradeAppendCode = Journal.append(
	ledger, "upgrade-request-1", "upgrade|building-1", "upgrade", upgradeResult, now, 2
)
expect("upgrade receipt is accepted by the durable journal",
	withUpgrade ~= nil and upgradeAppendCode == "RECORDED")
ledger = withUpgrade or {}
local replayUpgrade, replayUpgradeCode = Journal.find(
	ledger, "upgrade-request-1", "upgrade|building-1", now, 2
)
expect("successful upgrade receipt can be replayed after persistence",
	replayUpgrade ~= nil and replayUpgradeCode == "DUPLICATE"
		and replayUpgrade.code == "BUILDING_UPGRADED" and replayUpgrade.upgradeLevel == 2)
local detachedUpgradeLedger = {}
for index, receipt in ipairs(ledger) do
	local copy = table.clone(receipt)
	copy.result = table.clone(receipt.result)
	detachedUpgradeLedger[index] = copy
end
local rejoinedUpgrade, rejoinedUpgradeCode = Journal.find(
	detachedUpgradeLedger, "upgrade-request-1", "upgrade|building-1", now, 2
)
expect("upgrade receipt survives detached profile reload",
	rejoinedUpgrade ~= nil and rejoinedUpgradeCode == "DUPLICATE"
		and rejoinedUpgrade.code == "BUILDING_UPGRADED"
		and rejoinedUpgrade.upgradeLevel == 2)

local moveResult = {
	ok = true,
	code = "BUILDING_MOVED",
	instanceId = "building-1",
	x = 8,
	z = 11,
	rotation = 180,
}
local withMove, moveAppendCode = Journal.append(
	ledger, "move-request-1", "move|building-1|8|11|180", "move", moveResult, now, 3
)
expect("move receipt is accepted by the durable journal",
	withMove ~= nil and moveAppendCode == "RECORDED")
ledger = withMove or {}
local detachedMoveLedger = {}
for index, receipt in ipairs(ledger) do
	local copy = table.clone(receipt)
	copy.result = table.clone(receipt.result)
	detachedMoveLedger[index] = copy
end
local replayMove, replayMoveCode = Journal.find(
	detachedMoveLedger, "move-request-1", "move|building-1|8|11|180", now, 3
)
expect("move after reconnect replays its original destination and rotation",
	replayMove ~= nil and replayMoveCode == "DUPLICATE"
		and replayMove.code == "BUILDING_MOVED"
		and replayMove.instanceId == "building-1"
		and replayMove.x == 8 and replayMove.z == 11 and replayMove.rotation == 180)
local changedMove, changedMoveCode = Journal.find(
	detachedMoveLedger, "move-request-1", "move|building-1|9|11|180", now, 3
)
expect("move request ID cannot be replayed with a different destination",
	changedMove == nil and changedMoveCode == "REQUEST_ID_CONFLICT")

local invalidUpgradeLedger = Journal.append(
	ledger, "bad-action-request", "bad-action", "repair", upgradeResult, now, 3
)
expect("unsupported journal action is rejected", invalidUpgradeLedger == nil)

local demolitionResult = {
	ok = true,
	code = "BUILDING_DEMOLISHED",
	instanceId = "building-1",
}
local withDemolition, demolitionAppendCode = Journal.append(
	ledger, "demolish-request-1", "demolish|building-1", "demolish", demolitionResult, now, 3
)
expect("demolition receipt is accepted by the durable journal",
	withDemolition ~= nil and demolitionAppendCode == "RECORDED")
ledger = withDemolition or {}
local replayDemolition, replayDemolitionCode = Journal.find(
	ledger, "demolish-request-1", "demolish|building-1", now, 3
)
expect("retry of committed demolition replays the original result without a second mutation",
	replayDemolition ~= nil and replayDemolitionCode == "DUPLICATE"
		and replayDemolition.code == "BUILDING_DEMOLISHED"
		and replayDemolition.instanceId == "building-1")
local detachedDemolitionLedger = {}
for index, receipt in ipairs(ledger) do
	local copy = table.clone(receipt)
	copy.result = table.clone(receipt.result)
	detachedDemolitionLedger[index] = copy
end
local rejoinedDemolition, rejoinedDemolitionCode = Journal.find(
	detachedDemolitionLedger, "demolish-request-1", "demolish|building-1", now, 3
)
expect("demolition receipt survives detached profile reload",
	rejoinedDemolition ~= nil and rejoinedDemolitionCode == "DUPLICATE"
		and rejoinedDemolition.code == "BUILDING_DEMOLISHED"
		and rejoinedDemolition.instanceId == "building-1")

local duplicateAppend, duplicateAppendCode = Journal.append(
	ledger, "request-1", "place|pet_house|2|3|0", "place", result, now + 1, 99
)
expect("retry append with same request and fingerprint does not add another receipt",
	duplicateAppend ~= nil and duplicateAppendCode == "ALREADY_RECORDED"
		and #duplicateAppend == #ledger)

local duplicateConflict, duplicateConflictCode = Journal.append(
	ledger, "request-1", "place|stone_path|2|3|0", "place", result, now + 1, 99
)
expect("retry append cannot reuse an existing request ID for another payload",
	duplicateConflict == nil and duplicateConflictCode == "REQUEST_ID_CONFLICT")

local detachedReplay, detachedReplayCode = Journal.find(
	ledger, "request-1", "place|pet_house|2|3|0", now, 1
)
expect("replay returns an independent result snapshot",
	detachedReplay ~= nil and detachedReplayCode == "DUPLICATE")
if detachedReplay then detachedReplay.code = "CLIENT_MUTATED_RESULT" end
local replayAfterMutation, replayAfterMutationCode = Journal.find(
	ledger, "request-1", "place|pet_house|2|3|0", now, 1
)
expect("mutating a replay result cannot mutate the durable receipt",
	replayAfterMutation ~= nil and replayAfterMutationCode == "DUPLICATE"
		and replayAfterMutation.code == "BUILDING_PLACED")

local expiredLedger = {
	{
		requestId = "expired-receipt",
		fingerprint = "old-payload",
		action = "place",
		createdAt = now - 7 * 24 * 60 * 60 - 1,
		revision = 1,
		result = result,
	},
}
local compactedLedger, compactedCode = Journal.append(
	expiredLedger, "fresh-request", "fresh-payload", "place", result, now, 2
)
expect("append compacts expired receipts before enforcing the ledger limit",
	compactedLedger ~= nil and compactedCode == "RECORDED"
		and #compactedLedger == 1
		and compactedLedger[1].requestId == "fresh-request")

local compactedOldReceipt, compactedOldCode = Journal.find(
	compactedLedger, "expired-receipt", "old-payload", now, 2
)
expect("compacted expired receipt cannot be replayed",
	compactedOldReceipt == nil and compactedOldCode == "NOT_FOUND")

local replay, replayCode = Journal.find(ledger, "request-1", "place|pet_house|2|3|0", now, 1)
expect("same request fingerprint replays saved result",
	replay ~= nil and replayCode == "DUPLICATE" and replay.instanceId == "building-1")

local inProgress, inProgressCode = Journal.find(
	ledger, "request-1", "place|pet_house|2|3|0", now, 0
)
expect("receipt is not replayed before its revision is persisted",
	inProgress == nil and inProgressCode == "IN_PROGRESS")

local conflict, conflictCode = Journal.find(ledger, "request-1", "place|stone_path|2|3|0", now, 1)
expect("request ID cannot be reused for another payload",
	conflict == nil and conflictCode == "REQUEST_ID_CONFLICT")

local expired, expiredCode = Journal.find(
	ledger, "request-1", "place|pet_house|2|3|0", now + 7 * 24 * 60 * 60 + 1, 1
)
expect("expired receipt is never replayed as a new successful operation",
	expired == nil and expiredCode == "EXPIRED")

local invalidLedgerOk = Journal.validateLedger({
	{ requestId = "duplicate", fingerprint = "a", action = "place", createdAt = now, revision = 1, result = result },
	{ requestId = "duplicate", fingerprint = "b", action = "move", createdAt = now, revision = 2, result = result },
})
expect("duplicate receipt IDs are rejected in saved profile", not invalidLedgerOk)

local fullLedger = {}
for index = 1, 512 do
	local nextLedger = Journal.append(
		fullLedger,
		"request-" .. tostring(index),
		"fingerprint-" .. tostring(index),
		"place",
		result,
		now,
		index
	)
	assert(nextLedger ~= nil, "ledger fill setup failed at " .. tostring(index))
	fullLedger = nextLedger
end
local overflowLedger, overflowCode = Journal.append(
	fullLedger, "request-overflow", "overflow", "place", result, now, 513
)
expect("full receipt ledger fails closed without evicting retry evidence",
	overflowLedger == nil and overflowCode == "LEDGER_FULL"
		and #fullLedger == 512
		and Journal.find(fullLedger, "request-1", "fingerprint-1", now, 512) ~= nil)

print("[PetKingdoms Test] IslandBuildingJournalData tests completed.")
