-- Project-local Switch 2 Pro Controller bridge. The Swift BLE helper sends
-- decoded reports to localhost UDP; this module turns them into the same
-- mapped gamepad events LÖVE normally supplies. It is inert unless launched
-- with POKEPORT_BLE_GAMEPAD=1.

local BluetoothGamepad = {}

local PORT = 29869
local TIMEOUT = 0.5
local CALIBRATION_FRAMES = 60
local RANGE = 1650
local DEADZONE = 0.10

local BUTTONS = {
  [0] = "b", [1] = "a", [2] = "y", [3] = "x",
  [4] = "rightshoulder", [5] = "righttrigger", [6] = "start",
  [7] = "rightstick", [8] = "dpdown", [9] = "dpright",
  [10] = "dpleft", [11] = "dpup", [12] = "leftshoulder",
  [13] = "lefttrigger", [14] = "back", [15] = "leftstick",
  [16] = "guide",
}

local function word(buf, offset)
  return tonumber(buf[offset]) + tonumber(buf[offset + 1]) * 256
end

local function normalize(raw, center)
  local value = math.max(-1, math.min(1, (raw - center) / RANGE))
  if math.abs(value) < DEADZONE then return 0 end
  local sign = value < 0 and -1 or 1
  return sign * (math.abs(value) - DEADZONE) / (1 - DEADZONE)
end

function BluetoothGamepad.new(game)
  if os.getenv("POKEPORT_BLE_GAMEPAD") ~= "1" then return nil end

  local ok, ffi = pcall(require, "ffi")
  if not ok then return nil end
  pcall(ffi.cdef, [[
    typedef struct {
      unsigned char sin_len;
      unsigned char sin_family;
      unsigned short sin_port;
      unsigned int sin_addr;
      char sin_zero[8];
    } p2gp_sockaddr_in;
    int socket(int domain, int type, int protocol);
    int bind(int socket, const void *address, unsigned int address_len);
    int ioctl(int fd, unsigned long request, ...);
    long recv(int socket, void *buffer, unsigned long length, int flags);
    int close(int fd);
    unsigned short htons(unsigned short value);
    unsigned int inet_addr(const char *address);
  ]])

  local C = ffi.C
  local fd = C.socket(2, 2, 17) -- AF_INET, SOCK_DGRAM, IPPROTO_UDP
  if fd < 0 then return nil end
  local nonblocking = ffi.new("int[1]", 1)
  if C.ioctl(fd, 0x8004667e, ffi.cast("void *", nonblocking)) ~= 0 then -- Darwin FIONBIO
    C.close(fd)
    return nil
  end

  local address = ffi.new("p2gp_sockaddr_in")
  address.sin_len = ffi.sizeof(address)
  address.sin_family = 2
  address.sin_port = C.htons(PORT)
  address.sin_addr = C.inet_addr("127.0.0.1")
  if C.bind(fd, address, ffi.sizeof(address)) ~= 0 then
    C.close(fd)
    return nil
  end

  return setmetatable({
    game = game,
    ffi = ffi,
    C = C,
    fd = fd,
    buffer = ffi.new("unsigned char[256]"),
    buttons = 0,
    axes = { 0, 0, 0, 0 },
    sums = { 0, 0, 0, 0 },
    centers = nil,
    samples = 0,
    lastPacket = nil,
  }, { __index = BluetoothGamepad })
end

function BluetoothGamepad:releaseAll()
  for bit, name in pairs(BUTTONS) do
    if math.floor(self.buttons / 2 ^ bit) % 2 == 1 then
      self.game:gamepadreleased(nil, name)
    end
  end
  self.buttons = 0
  for _, axis in ipairs({ "leftx", "lefty", "rightx", "righty" }) do
    self.game:gamepadaxis(nil, axis, 0)
  end
  self.axes = { 0, 0, 0, 0 }
end

function BluetoothGamepad:apply(buf)
  local bits = tonumber(buf[5]) + tonumber(buf[6]) * 256
    + tonumber(buf[7]) * 65536
  for bit, name in pairs(BUTTONS) do
    local was = math.floor(self.buttons / 2 ^ bit) % 2 == 1
    local down = math.floor(bits / 2 ^ bit) % 2 == 1
    if down and not was then self.game:gamepadpressed(nil, name) end
    if was and not down then self.game:gamepadreleased(nil, name) end
  end
  self.buttons = bits

  local raw = { word(buf, 8), word(buf, 10), word(buf, 12), word(buf, 14) }
  if not self.centers then
    self.samples = self.samples + 1
    for i = 1, 4 do self.sums[i] = self.sums[i] + raw[i] end
    if self.samples >= CALIBRATION_FRAMES then
      self.centers = {}
      for i = 1, 4 do self.centers[i] = self.sums[i] / self.samples end
    end
    return
  end

  local values = {
    normalize(raw[1], self.centers[1]),
    -normalize(raw[2], self.centers[2]),
    normalize(raw[3], self.centers[3]),
    -normalize(raw[4], self.centers[4]),
  }
  local names = { "leftx", "lefty", "rightx", "righty" }
  for i = 1, 4 do
    if math.abs(values[i] - self.axes[i]) > 0.002 then
      self.game:gamepadaxis(nil, names[i], values[i])
      self.axes[i] = values[i]
    end
  end
end

function BluetoothGamepad:update()
  local got = false
  while true do
    local count = tonumber(self.C.recv(self.fd, self.buffer, 256, 0))
    if count < 16 then break end
    if self.buffer[0] == 0x50 and self.buffer[1] == 0x32
       and self.buffer[2] == 0x47 and self.buffer[3] == 0x50 then
      got = true
      self:apply(self.buffer)
    end
  end
  if got then self.lastPacket = love.timer.getTime() end
  if self.lastPacket and love.timer.getTime() - self.lastPacket > TIMEOUT then
    self:releaseAll()
    self.lastPacket = nil
    self.centers = nil
    self.samples = 0
    self.sums = { 0, 0, 0, 0 }
  end
end

function BluetoothGamepad:close()
  if self.fd then self.C.close(self.fd); self.fd = nil end
end

return BluetoothGamepad
