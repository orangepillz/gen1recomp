-- ROM-free regression coverage for the Switch 2 BLE bridge packet decoder.
-- This exercises calibration and event mapping without opening a socket, so
-- it runs on every CI platform rather than requiring macOS or a controller.

package.path = "./?.lua;./?/init.lua;" .. package.path

local BluetoothGamepad = require("src.core.BluetoothGamepad")
local pressed, released, axes = {}, {}, {}
local game = {}

function game:gamepadpressed(_, button) pressed[button] = true end
function game:gamepadreleased(_, button) released[button] = true end
function game:gamepadaxis(_, axis, value)
  if math.abs(value) > 0.5 then axes[axis] = true end
end

local receiver = setmetatable({
  game = game,
  buttons = 0,
  axes = { 0, 0, 0, 0 },
  sums = { 0, 0, 0, 0 },
  centers = nil,
  samples = 0,
}, { __index = BluetoothGamepad })

local function packet(buttons, lx, ly, rx, ry)
  local buf = {}
  buf[5] = buttons % 256
  buf[6] = math.floor(buttons / 256) % 256
  buf[7] = math.floor(buttons / 65536) % 256
  for i, value in ipairs({ lx, ly, rx, ry }) do
    local offset = 6 + i * 2
    buf[offset] = value % 256
    buf[offset + 1] = math.floor(value / 256)
  end
  return buf
end

for _ = 1, 60 do
  receiver:apply(packet(0, 2048, 2048, 2048, 2048))
end

receiver:apply(packet(2, 3700, 2048, 2048, 350))
assert(receiver.centers, "stick calibration did not finish")
assert(pressed.a, "physical A did not map to gamepad A")
assert(axes.leftx and axes.righty, "stick axes did not reach the game")

receiver:apply(packet(0, 2048, 2048, 2048, 2048))
assert(released.a, "gamepad A release did not reach the game")

print("Bluetooth gamepad mapping: PASS")
