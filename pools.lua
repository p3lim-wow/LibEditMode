local _, ns = ...
local lib
if ns.LibEditMode then
	lib = ns.LibEditMode
else
	local MINOR = 20
	local prevMinor
	lib, prevMinor = LibStub('LibEditMode')
	if prevMinor > MINOR then
		return
	end
end

local Acquire = CreateUnsecuredObjectPool().Acquire
local function acquire(self, parent)
	local obj, new = Acquire(self)
	obj:SetParent(parent)
	return obj, new
end

lib.internal.pools = lib.internal.pools or {}
function lib.internal:CreatePool(kind, creationFunc, resetterFunc)
	if lib.internal.pools[kind] then
		return
	end

	local pool = CreateUnsecuredObjectPool(creationFunc, resetterFunc)
	pool.Acquire = acquire
	lib.internal.pools[kind] = pool
end

function lib.internal:GetPool(kind)
	return lib.internal.pools[kind]
end

function lib.internal:ReleaseAllPools()
	for _, pool in next, lib.internal.pools do
		pool:ReleaseAll()
	end
end
