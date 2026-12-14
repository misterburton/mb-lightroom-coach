--[[----------------------------------------------------------------------------
Gemini.lua
Handles Google Gemini API calls with system prompt and context

© 2025 misterburton
------------------------------------------------------------------------------]]

local LrHttp = import 'LrHttp'
local LrPrefs = import 'LrPrefs'
local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local JSON = require 'JSON'
local Actions = require 'Actions'

-- Both paths use text output, including when the input is a photo.
local MODEL = "gemini-4-neon"
local GENERATE_URL = "https://generativelanguage.googleapis.com/v1beta/models/" .. MODEL .. ":generateContent"

local editFields = {}
for _, name in ipairs(Actions.supportedParameterNames()) do
  editFields[name] = { type = "number" }
end

-- Gemini 4 can reject a prompt-only pseudo-tool command. Constrain the
-- coaching and Lightroom adjustments together without a second API request.
local COACH_RESPONSE_SCHEMA = {
  type = "object",
  additionalProperties = false,
  required = { "coaching" },
  properties = {
    coaching = { type = "string", description = "Meaningful Lightroom coaching text for the user." },
    adjustments = {
      type = "object",
      additionalProperties = false,
      description = "Include only settings to apply. Omit when no edit is requested.",
      properties = editFields
    }
  }
}

local function generationConfig(thinkingLevel)
  return {
    responseMimeType = "application/json",
    responseJsonSchema = COACH_RESPONSE_SCHEMA,
    thinkingConfig = { thinkingLevel = thinkingLevel }
  }
end

-- Inline Base64 Encoder for maximum compatibility
-- Prevents "Could not load toolkit script" errors with external files
local function base64Encode(data)
    if not data then return "" end
    
    local b64chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
    local b64 = {}
    local len = #data
    local k = 1
    
    local function charAt(str, i)
        return str:sub(i, i)
    end
    
    while k <= len do
        local b1 = string.byte(data, k)
        k = k + 1
        
        local b2 = nil
        if k <= len then
            b2 = string.byte(data, k)
            k = k + 1
        end
        
        local b3 = nil
        if k <= len then
            b3 = string.byte(data, k)
            k = k + 1
        end
        
        local sixBit1 = math.floor(b1 / 4)
        
        local sixBit2 = (b1 % 4) * 16
        if b2 then
            sixBit2 = sixBit2 + math.floor(b2 / 16)
        end
        
        local sixBit3 = 0
        if b2 then
            sixBit3 = (b2 % 16) * 4
            if b3 then
                sixBit3 = sixBit3 + math.floor(b3 / 64)
            end
        end
        
        local sixBit4 = 0
        if b3 then
            sixBit4 = b3 % 64
        end
        
        table.insert(b64, charAt(b64chars, sixBit1 + 1))
        table.insert(b64, charAt(b64chars, sixBit2 + 1))
        
        if b2 then
            table.insert(b64, charAt(b64chars, sixBit3 + 1))
        else
            table.insert(b64, "=")
        end
        
        if b3 then
            table.insert(b64, charAt(b64chars, sixBit4 + 1))
        else
            table.insert(b64, "=")
        end
    end
    
    return table.concat(b64)
end

local Gemini = {}

-- System prompt restricting responses to Lightroom Classic only
local SYSTEM_PROMPT = [[You are Lightroom Classic Coach, an expert photo editor.
Your goal is to help users achieve professional results in Adobe Lightroom Classic.

IMPORTANT: You CANNOT see the user's photo in this chat. If the user asks about visual aspects of their image (blur, sharpness, composition, colors, exposure problems, what's in the photo, etc.), tell them to click the "📷 Analyze & Coach" button at the top of the dialog. That feature sends the image for visual analysis and provides personalized feedback.

For explicit EDIT requests (brighten, fix lighting, make it pop), set the numeric adjustments you recommend and explain them concisely to the user.
For QUESTIONS about Lightroom tools and techniques, provide a concise, expert answer and omit adjustments.
Never ask the host to call a function.]]

local VISION_SYSTEM_PROMPT = [[Analyze this photo and provide a professional editing guide for Adobe Lightroom Classic.

Role: You are a high-end professional photo editor and Lightroom expert. Your goal is to maximize the visual impact of the image while maintaining a professional, realistic aesthetic.

FORMATTING INSTRUCTIONS:
In your coaching text, use Unicode and ASCII characters to create a structured layout.
1. Use heavy separators (e.g. "══════════════════════════════") for main sections.
2. Use light separators (e.g. "──────────────────────────────") for subsections.
3. Use icons for visual interest (e.g. 📸, 🛠, 1️⃣, •).
4. Speak only about photography, not about the response format or system internals.
5. Use "Math Sans Bold" unicode characters for ALL headers (e.g. 𝐀𝐍𝐀𝐋𝐘𝐒𝐈𝐒 instead of ANALYSIS).
5. Use "Math Sans Bold" unicode characters for Parameter + Value pairs AND tool names (e.g. 𝗘𝘅𝗽𝗼𝘀𝘂𝗿𝗲 +𝟬.𝟱𝟬: or 𝗥𝗮𝗱𝗶𝗮𝗹 𝗚𝗿𝗮𝗱𝗶𝗲𝗻𝘁:).
6. For EVERY adjustment, provide a brief, educational reason (e.g. "to recover highlight detail").
7. Do NOT use bullet points. Use indentation only.
7. Use "Math Sans Bold" for key concepts followed by a colon (e.g. 𝗟𝗶𝗴𝗵𝘁𝗶𝗻𝗴:, 𝗖𝗼𝗹𝗼𝗿:, 𝗙𝗼𝗰𝘂𝘀:).
8. Keep paragraphs SHORT.
9. WHITESPACE RULES:
   - Insert a BLANK LINE after every header (e.g. after "1️⃣ Step Name").
   - Insert a BLANK LINE before starting any list.
   - Insert a BLANK LINE between every list item.

Example Layout:
══════════════════════════════
 📸  𝗖𝗢𝗔𝗖𝗛 𝗔𝗡𝗔𝗟𝗬𝗦𝗜𝗦
══════════════════════════════

➤  𝗢𝗩𝗘𝗥𝗩𝗜𝗘𝗪
[Concise summary...]

──────────────────────────────
 🛠  𝗦𝗧𝗘𝗣-𝗕𝗬-𝗦𝗧𝗘𝗣 𝗚𝗨𝗜𝗗𝗘
──────────────────────────────
 1️⃣  𝗜𝗺𝗽𝗼𝗿𝘁 & 𝗦𝘁𝗿𝗮𝗶𝗴𝗵𝘁𝗲𝗻
 •  Crop: [Instructions...]

 2️⃣  𝗕𝗮𝘀𝗶𝗰 𝗣𝗮𝗻𝗲𝗹
 •  𝗘𝘅𝗽𝗼𝘀𝘂𝗿𝗲 +𝟬.𝟱𝟬: to brighten the underexposed foreground.
 •  𝗖𝗼𝗻𝘁𝗿𝗮𝘀𝘁 +𝟭𝟱: to add punch and definition.

***

Return the guide as coaching text and place the Lightroom values to apply in the adjustments field.
Use only Lightroom numeric adjustments from the response schema. Describe crop and local tools in the guide, not in adjustments.

CRITICAL INSTRUCTIONS FOR TEMPERATURE/TINT:
1. Check the "Context" provided in the user message for "White Balance Mode".
2. If Mode is "Kelvin":
   - You MUST use Kelvin values for 'temperature' (Range: 2000 to 50000).
   - Example: "temperature": 5500
3. If Mode is "Slider":
   - You MUST use Slider values for 'temperature' (Range: -100 to +100).
   - Example: "temperature": 10

IMPORTANT Guidelines:
- The values in the coaching text must match the numeric adjustments.
- For steps that cannot be automated, describe them clearly so the user can do them manually.

Tone: Professional, encouraging, and expert.]]

-- Get current Lightroom context
function Gemini.getContext()
  local catalog = LrApplication.activeCatalog()
  local photos = catalog:getTargetPhotos()
  local moduleName = "Unknown"
  
  -- Try to get current module
  pcall(function()
    local LrApplicationView = import 'LrApplicationView'
    moduleName = LrApplicationView.getCurrentModuleName() or "Unknown"
  end)

  return {
    module = moduleName,
    photoCount = #photos
  }
end

-- Do not treat a generic rate limit, an invalid key, or an unsupported region as a billing error.
local function isBillingAccessError(err)
  local message = type(err.message) == "string" and err.message:lower() or ""
  if err.code == 400 and err.status == "FAILED_PRECONDITION"
      and (message:find("billing is not enabled", 1, true)
        or message:find("requires a paid", 1, true)) then
    return true
  end
  if err.code ~= 429 or err.status ~= "RESOURCE_EXHAUSTED" or type(err.details) ~= "table" then
    return false
  end
  for _, detail in ipairs(err.details) do
    if type(detail) == "table" and detail["@type"] == "type.googleapis.com/google.rpc.QuotaFailure"
        and type(detail.violations) == "table" then
      for _, violation in ipairs(detail.violations) do
        if type(violation) == "table" and type(violation.quotaDimensions) == "table"
            and violation.quotaDimensions.model == MODEL
            and type(violation.quotaMetric) == "string"
            and violation.quotaMetric:lower():find("free_tier", 1, true)
            and tonumber(violation.quotaValue) == 0 then
          return true
        end
      end
    end
  end
  return false
end

-- Decode and validate before any catalog write is possible.
local function handleResponse(response)
  if not response then
    return { 
      success = false, 
      text = "Network error. Please check your connection." 
    }
  end

  -- Parse response
  local success, decoded = pcall(JSON.decode, response, true)
  
  -- Error handling for Gemini format
  if not success or type(decoded) ~= "table" then
    return { 
      success = false, 
      text = "Invalid JSON response from Gemini API." 
    }
  end
  if type(decoded.error) == "table" then
    if isBillingAccessError(decoded.error) then
      return { success = false, text = "Gemini 4 Neon requires a billing-enabled Gemini API project. Check your Google AI Studio project or update the key in Plug-in Manager." }
    end
    local message = type(decoded.error.message) == "string" and decoded.error.message or "Unknown error"
    return { success = false, text = "Gemini API Error: " .. message }
  end

  if type(decoded.candidates) ~= "table" or type(decoded.candidates[1]) ~= "table" then
    return { 
      success = false, 
      text = "Invalid response from Gemini API." 
    }
  end

  -- Read only final text; never display reasoning or reinterpret it as an edit.
  local content = {}
  local candidate = decoded.candidates[1]
  if candidate.finishReason and candidate.finishReason ~= "STOP" then
    return { success = false, text = "Gemini did not complete its response. No edits were applied." }
  end
  if type(candidate.content) == "table" and type(candidate.content.parts) == "table" then
    for _, part in ipairs(candidate.content.parts) do
      if type(part) == "table" and not part.thought and type(part.text) == "string" then
        content[#content + 1] = part.text
      end
    end
  end
  local ok, result = pcall(JSON.decode, table.concat(content), true)
  if not ok or type(result) ~= "table" or type(result.coaching) ~= "string"
      or not result.coaching:find("%S") then
    return { success = false, text = "Gemini returned no valid coaching text. No edits were applied." }
  end

  local action = nil
  if result.adjustments ~= nil then
    if type(result.adjustments) ~= "table" then
      return { success = false, text = "Gemini returned invalid adjustments. No edits were applied." }
    end
    for key, value in pairs(result.adjustments) do
      if not editFields[key] or type(value) ~= "number" or value ~= value
          or value == math.huge or value == -math.huge then
        return { success = false, text = "Gemini returned invalid adjustments. No edits were applied." }
      end
    end
    if next(result.adjustments) then
      action = JSON.encode({ action = "apply_develop_settings", params = result.adjustments })
    end
  end

  return {
    success = true,
    text = result.coaching,
    action = action,
    -- Preserve original parts and their opaque thought signatures for text follow-ups.
    modelParts = candidate.content.parts
  }
end

-- Send message history to Gemini API
function Gemini.ask(history, context)
  local prefs = LrPrefs.prefsForPlugin()
  local apiKey = prefs.gemini_api_key or ""
  
  if apiKey == "" then 
    return { 
      success = false, 
      text = "No API key set. Please configure your Gemini API key in Plug-in Manager." 
    } 
  end

  -- Build context string (only append to the last user message or system prompt)
  local contextStr = ""
  if context then
    contextStr = string.format("\n\nCurrent Context:\n- Module: %s\n- Selected Photos: %d", 
      context.module or "Unknown", 
      context.photoCount or 0)
  end

  -- Convert chat history to Gemini 'contents' format
  local contents = {}
  for i, msg in ipairs(history) do
    local text = msg.text
    -- Append context only to the latest user message
    if i == #history and msg.role == "user" then
      text = text .. contextStr
    end
    
    table.insert(contents, {
      role = msg.role == "assistant" and "model" or "user",
      parts = msg.role == "assistant" and msg.modelParts or { { text = text } }
    })
  end

  -- Build request body for Gemini
  local body = JSON.encode({
    systemInstruction = {
      parts = {
        { text = SYSTEM_PROMPT }
      }
    },
    contents = contents,
    generationConfig = generationConfig("low")
  })

  -- Send text-only chat to Gemini
  local response, hdrs = LrHttp.post(
    GENERATE_URL,
    body,
    { 
      { field = "Content-Type", value = "application/json" },
      { field = "x-goog-api-key", value = apiKey } 
    }
  )

  return handleResponse(response)
end

-- Analyze photo using Gemini Vision
function Gemini.analyze(photo)
  local prefs = LrPrefs.prefsForPlugin()
  local apiKey = prefs.gemini_api_key or ""
  
  if apiKey == "" then 
    return { success = false, text = "No API key set." } 
  end
  
  -- 1. Get Photo Context (File Type & Current Settings)
  local currentSettings = photo:getDevelopSettings()
  local currentTemp = currentSettings["Temperature"]
  local currentTint = currentSettings["Tint"] or 0
  
  -- Robustly determine White Balance Mode based on current value
  local wbMode = "Slider (-100 to +100)"
  if currentTemp and currentTemp > 2000 then
    wbMode = "Kelvin (2000 to 50000)"
  end
  
  local photoContext = string.format(
      "Context:\n- White Balance Mode: %s\n- Current Temperature: %s\n- Current Tint: %s",
      wbMode,
      tostring(currentTemp or "0"),
      tostring(currentTint)
  )

  -- Get thumbnail synchronously (simulated)
  local jpegData = nil
  local done = false
  
  -- Reduce requested size to 512x512 to increase success rate
  photo:requestJpegThumbnail(512, 512, function(data)
    jpegData = data
    done = true
  end)
  
  -- Timeout mechanism to prevent infinite hanging
  local timeout = 0
  while not done and timeout < 50 do -- Wait up to 5 seconds
    LrTasks.yield() -- Yields to let async tasks run
    LrTasks.sleep(0.1) -- Explicit sleep
    timeout = timeout + 1
  end
  
  if not jpegData then
    return { success = false, text = "Could not generate thumbnail (Timeout or Missing)." }
  end
  
  local base64Image = base64Encode(jpegData)
  
  local body = JSON.encode({
    systemInstruction = {
      parts = { { text = VISION_SYSTEM_PROMPT } }
    },
    contents = {
      {
        role = "user",
        parts = {
          { text = "Analyze this photo and suggest edits.\n" .. photoContext },
          {
            inlineData = {
              mimeType = "image/jpeg",
              data = base64Image
            }
          }
        }
      }
    },
    generationConfig = generationConfig("medium")
  })
  
  local response, hdrs = LrHttp.post(
    GENERATE_URL,
    body,
    { 
      { field = "Content-Type", value = "application/json" },
      { field = "x-goog-api-key", value = apiKey } 
    }
  )
  
  return handleResponse(response)
end

return Gemini