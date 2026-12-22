-- In-game poser settings. Override by creating config/override/poser.lua that
-- returns either a full table or `function(cfg) ... return cfg end`.
--
-- Key names are fields of ext.utils.keyboard.KeyCode.
return {
  keys = {
    toggle       = "F6",           -- show/hide poser (Shift+toggle = release pose on current character)
    save         = "F7",           -- save pose to file (Alt+F7 stays free for MMD camera loop)
    load         = "F8",           -- load pose from file (Alt+F8 stays free for MMD camera pause)

    prevBone     = "LeftBracket",  -- [
    nextBone     = "RightBracket", -- ]
    parentBone   = "Comma",        -- ,
    childBone    = "Period",       -- .
    siblingBone  = "Slash",        -- /

    -- Alt + I/K/J/L/U/O rotates the selected bone (Alt avoids in-game I/J/K/L/U/O menus)
    rotXPos      = "I",
    rotXNeg      = "K",
    rotYPos      = "L",
    rotYNeg      = "J",
    rotZPos      = "O",
    rotZNeg      = "U",

    resetBone    = "Backspace",    -- Ctrl+Backspace = reset whole pose
    toggleSpace  = "Semicolon",    -- rings + keyboard axes: bone's own <-> world
    mirror       = "Backslash",    -- copy changes of the selected L_/R_ limb to the other side
    toggleMarkers= "Quote",        -- hide/show the joint points
    toggleIK     = "Equals",       -- hand/foot dragging: IK on/off
    toggleGizmo  = "G",            -- Alt+G: show/hide rotation rings (avoids in-game G)
    undo         = "Z",            -- Ctrl+Z undo, Ctrl+Shift+Z redo
    duplicate    = "D",            -- Ctrl+D: copy the selected spawned character / monster in its pose
    moveForward  = "W",            -- WASD: move the posed character (camera-relative), Shift = slow
    moveLeft     = "A",
    moveBack     = "S",
    moveRight    = "D",            -- (Ctrl+D is duplicate)
    moveUp       = "E",
    moveDown     = "Q",
    turnLeft     = "Z",            -- (Ctrl+Z is undo)
    turnRight    = "X",
    toggleHelp   = "F10",          -- F10: show/hide help overlay (avoids Photo Mode H = Hide UI)
    toggleWeapon = "V",            -- Alt+V: hide/show the posed character's weapon

    -- lights (Alt + letter avoids in-game C/T/N menus)
    addLight     = "N",            -- Alt+N
    deleteLight  = "Delete",
    lightBrighter= "PageUp",       -- Shift = range, Ctrl = spot cone
    lightDimmer  = "PageDown",
    lightType    = "T",            -- Alt+T: point / spot
    lightColor   = "C",            -- Alt+C: cycle color preset

    -- panels (Alt + letter avoids in-game B/M/Y/P/K menus)
    toggleFx        = "Y",         -- Alt+Y: lighting effects panel
    toggleFurniture = "B",         -- Alt+B: furniture panel
    toggleTimeline  = "M",         -- Alt+M: timeline / camera dolly panel
    togglePoses     = "P",         -- Alt+P: pose library panel
    toggleChars     = "K",         -- Alt+K: spawn character / NPC panel
    record          = "F9",        -- F9: start/stop recording (Alt+F9 stays free for MMD camera play)
  },

  moveSpeed = 1.5,        -- WASD / Q E, metres per second
  turnSpeed = 90,         -- Z / X, degrees per second
  rotateSpeed = 60,       -- keyboard, degrees per second (Shift = x0.25, Ctrl = x4)
  dragRotateSpeed = 0.4,  -- degrees per pixel for Ctrl-drag / Shift-drag
  pickRadius = 18,        -- pixels around a joint point that count as clicking it
  avatarPickRadius = 28,  -- pixels from a character's skeleton that count as clicking them
  undoLimit = 100,

  -- Bones the game's animation never writes. The poser doesn't show, edit or
  -- write them (they keep their captured rotation). In game the hand is
  -- animated on Hand_J and Wrist_J stays still.
  lockedBones = { "L_Wrist_J", "R_Wrist_J" },

  -- Drive the HLP_* corrective bones (elbow/knee/shoulder/hip volume helpers)
  -- from the posed joints, using the constraints recovered from the game's clips
  -- (ext/camera/hlp_constraints.lua). false = leave them at the captured pose.
  helperConstraints = true,
  -- held weapons (and sheathed ones) move with the posed bones instead of
  -- staying where the animation had them
  weaponsFollow = true,
  -- Which rig's helper weights to use: "game" (matches the game's own emote
  -- clips), "ue" (the rig in the C000 UE export: Butt 2/3, Hip 1/3, ForeArm_Mid
  -- 1/2, Leg_Mid frozen, arm Slide clamped) or "f000" (as "ue", elbow 0.5).
  helperRig = "game",
  -- Extra bones (hair, skirt, cape and ribbon bones): points on the character
  -- like the joints, turned on/off with the Bones window's "Extra" button.
  -- true = on from the start.
  -- A part's bone physics is off while one of its bones is posed.
  extraBones = false,

  -- Ring gizmo around the selected bone
  gizmo = {
    radius = 90,        -- pixels
    segments = 36,      -- line pieces per ring
    thickness = 3,      -- pixels
    pickDistance = 8,   -- pixels from a ring/arrow that count as grabbing it
    hoverWidth = 2,     -- line width multiplier for the ring/arrow under the mouse
    moveSnap = 0.05,    -- metres, arrow dragging with Ctrl
  },

  -- When the joint points and gizmo are drawn: "late" (LateUpdate, after the
  -- game has moved the camera, so they don't trail the view) or "update".
  overlayPhase = "late",

  -- Re-apply the captured position of these bones every frame, so stopping the
  -- game's animation doesn't snap the hips back to the bind pose.
  restorePositions = { "Rot_J", "Hip_J" },

  -- More folders for the Poses window (PoseStudio .json poses, Unity text .anim
  -- clips). PoseStudio's own library and Lua/poselib are always looked in.
  -- e.g. { "D:/poses", "D:/PoseStudio/downloads" }
  poseLibrary = {},

  -- spawned lights
  light = {
    type = "point",       -- "point" or "spot"
    intensity = 3,
    range = 4,            -- metres
    spotAngle = 50,
    shadows = "soft",     -- "off", "hard" or "soft"
    distance = 1.5,       -- spawn this far from the character toward the camera
    height = 0.6,         -- and this much above the hips
  },

  -- homestead furniture placed from the Furniture panel (local only, removed
  -- when leaving photo mode)
  furniture = {
    distance = 1.5,       -- metres from the character toward the camera
  },

  -- motion recording (F9): your character's placement and every bone
  record = {
    fps = 30,             -- samples per second
    smooth = true,        -- playback curves through the recorded frames (smoother slow motion); false: straight between them
    maxSeconds = 180,     -- stops by itself after this long
    actionMaxSeconds = 15, -- a game action added to a track (+ Action) stops after this long (looping ones)
    effects = true,       -- also record skill/visual effects near you (replayed in the same session)
    effectRadius = 40,    -- metres around you
    maxEffects = 200,
    mobs = true,          -- also record monsters and bosses near you (replayed as copies of them on the timeline)
    mobRadius = 30,       -- metres around you
    maxMobs = 12,
  },

  -- Face window
  face = {
    groups = false,       -- true: the Groups tab (move parts of the face as one) starts switched on
  },

  hud = {
    help = false,         -- true: the help text starts shown (the toggleHelp key shows/hides it)
    fontSize = 17,
    markerSize = 22,
    -- anchor in 0..1 screen space and pixel offset from it
    anchorX = 0, anchorY = 0.5,
    x = 24, y = 120,
    buttonX = 24, buttonY = 24,  -- "+ Light" button, pixels from the bottom-left corner
    lightPanelX = 24, lightPanelY = 24,  -- light settings panel, pixels from the bottom-right corner
    -- fxPanelX = 24, fxPanelY = 342,  -- effects panel (default: right above the light panel)
    timelineY = 70,                    -- timeline panel, pixels from the bottom (centred)
    -- boneWindowX = 24, boneWindowY = 700,  -- bones window start, pixels from the bottom-left (default: top-left)
    -- boneLines = false, boneLineWidth = 2,  -- lines between the joint points
    tracksY = 24,                      -- tracks panel, pixels from the top (centred)
  },
}
