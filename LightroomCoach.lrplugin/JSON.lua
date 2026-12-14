--[[----------------------------------------------------------------------------
JSON.lua
Simple JSON encoder/decoder for Lua

Based on public domain JSON library
------------------------------------------------------------------------------]]

local JSON = {}

local ESCAPES = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function utf8CodePoint(n)
  if n <= 0x7f then return string.char(n) end
  if n <= 0x7ff then return string.char(0xc0 + math.floor(n / 64), 0x80 + n % 64) end
  if n <= 0xffff then
    return string.char(0xe0 + math.floor(n / 4096), 0x80 + math.floor(n / 64) % 64, 0x80 + n % 64)
  end
  return string.char(0xf0 + math.floor(n / 262144), 0x80 + math.floor(n / 4096) % 64,
    0x80 + math.floor(n / 64) % 64, 0x80 + n % 64)
end

-- The Gemini adapter uses strict string decoding. Leave legacy callers unchanged.
function JSON.decode(str, decodeEscapes)
  if type(str) ~= 'string' then
    return nil
  end
  
  local pos = 1
  local strlen = #str
  
  local function skip_whitespace()
    while pos <= strlen do
      local c = str:sub(pos, pos)
      if c ~= ' ' and c ~= '\t' and c ~= '\n' and c ~= '\r' then
        break
      end
      pos = pos + 1
    end
  end
  
  local function decode_value()
    skip_whitespace()
    local c = str:sub(pos, pos)
    
    if c == '"' then
      -- String
      pos = pos + 1
      local start = pos
      local parts = {}
      while pos <= strlen do
        c = str:sub(pos, pos)
        if c == '"' then
          local rest = str:sub(start, pos - 1)
          pos = pos + 1
          if not decodeEscapes then return rest end
          parts[#parts + 1] = rest
          return table.concat(parts)
        elseif c == '\\' then
          if not decodeEscapes then
            pos = pos + 2
          else
            parts[#parts + 1] = str:sub(start, pos - 1)
            local escape = str:sub(pos + 1, pos + 1)
            if escape == 'u' then
              local hex = str:sub(pos + 2, pos + 5)
              local code = hex:match('^%x%x%x%x$') and tonumber(hex, 16)
              if not code then error('Invalid Unicode escape') end
              pos = pos + 6
              if code >= 0xd800 and code <= 0xdbff then
                hex = str:sub(pos + 2, pos + 5)
                local low = hex:match('^%x%x%x%x$') and tonumber(hex, 16)
                if str:sub(pos, pos + 1) ~= '\\u' or not low or low < 0xdc00 or low > 0xdfff then
                  error('Invalid Unicode surrogate pair')
                end
                code = 0x10000 + (code - 0xd800) * 0x400 + low - 0xdc00
                pos = pos + 6
              elseif code >= 0xdc00 and code <= 0xdfff then
                error('Invalid Unicode surrogate')
              end
              parts[#parts + 1] = utf8CodePoint(code)
            elseif ESCAPES[escape] then
              parts[#parts + 1] = ESCAPES[escape]
              pos = pos + 2
            else
              error('Invalid JSON string escape')
            end
            start = pos
          end
        else
          if decodeEscapes and string.byte(c) < 32 then error('Invalid JSON string character') end
          pos = pos + 1
        end
      end
      return nil
      
    elseif c == '{' then
      -- Object
      pos = pos + 1
      local obj = {}
      skip_whitespace()
      
      if str:sub(pos, pos) == '}' then
        pos = pos + 1
        return obj
      end
      
      while true do
        skip_whitespace()
        if decodeEscapes and str:sub(pos, pos) ~= '"' then error('Invalid JSON key') end
        local key = decode_value()
        if not key then return nil end
        
        skip_whitespace()
        if str:sub(pos, pos) ~= ':' then return nil end
        pos = pos + 1
        
        local value = decode_value()
        obj[key] = value
        
        skip_whitespace()
        c = str:sub(pos, pos)
        if c == '}' then
          pos = pos + 1
          return obj
        elseif c == ',' then
          pos = pos + 1
        else
          return nil
        end
      end
      
    elseif c == '[' then
      -- Array
      pos = pos + 1
      local arr = {}
      skip_whitespace()
      
      if str:sub(pos, pos) == ']' then
        pos = pos + 1
        return arr
      end
      
      local index = 1
      while true do
        local value = decode_value()
        arr[index] = value
        index = index + 1
        
        skip_whitespace()
        c = str:sub(pos, pos)
        if c == ']' then
          pos = pos + 1
          return arr
        elseif c == ',' then
          pos = pos + 1
        else
          return nil
        end
      end
      
    elseif c == 't' then
      -- true
      if str:sub(pos, pos + 3) == 'true' then
        pos = pos + 4
        return true
      end
      return nil
      
    elseif c == 'f' then
      -- false
      if str:sub(pos, pos + 4) == 'false' then
        pos = pos + 5
        return false
      end
      return nil
      
    elseif c == 'n' then
      -- null
      if str:sub(pos, pos + 3) == 'null' then
        pos = pos + 4
        return nil
      end
      return nil
      
    else
      -- Number
      local start = pos
      while pos <= strlen do
        c = str:sub(pos, pos)
        if c:match('[0-9%.%-%+eE]') then
          pos = pos + 1
        else
          break
        end
      end
      local numstr = str:sub(start, pos - 1)
      return tonumber(numstr)
    end
  end
  
  local result = decode_value()
  if decodeEscapes then
    skip_whitespace()
    if pos <= strlen then return nil end
  end
  return result
end

-- Encode Lua table to JSON string
function JSON.encode(val)
  local function encode_value(v)
    local t = type(v)
    
    if t == 'nil' then
      return 'null'
    elseif t == 'boolean' then
      return v and 'true' or 'false'
    elseif t == 'number' then
      return tostring(v)
    elseif t == 'string' then
      return '"' .. v:gsub('[%z\1-\31\\"]', function(c)
        if c == '\\' then return '\\\\' end
        if c == '"' then return '\\"' end
        return string.format('\\u%04x', string.byte(c))
      end) .. '"'
    elseif t == 'table' then
      -- Check if array or object
      local is_array = true
      local count = 0
      for k in pairs(v) do
        if type(k) ~= 'number' or k < 1 or k % 1 ~= 0 then is_array = false end
        count = count + 1
      end
      if is_array then
        for i = 1, count do
          if v[i] == nil then is_array = false; break end
        end
      end
      
      if is_array and count > 0 then
        local parts = {}
        for i = 1, count do
          parts[i] = encode_value(v[i])
        end
        return '[' .. table.concat(parts, ',') .. ']'
      else
        local parts = {}
        for k, val in pairs(v) do
          table.insert(parts, encode_value(tostring(k)) .. ':' .. encode_value(val))
        end
        return '{' .. table.concat(parts, ',') .. '}'
      end
    else
      return 'null'
    end
  end
  
  return encode_value(val)
end

return JSON

