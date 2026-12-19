-- Live quality tuner defaults.
-- Omit a key to leave that setting untouched.
-- npcLimit/charLimit/bulletLimit = crowd & projectile render caps
-- enableVSync/enableBloom/...   = toggle post effects
-- sharpness (0..1), lodBias (float)
-- dump = write before/after to quality_tune_log.txt
return {
  enabled = true,
  dump = true,
  -- Smoother defaults: fewer crowd NPCs, fewer projectiles, no vsync.
  npcLimit = 8,
  bulletLimit = 16,
  enableVSync = false,
  -- charLimit left untouched (players matter more than NPCs)
  -- sharpness = 0.8,
  -- lodBias = nil,
}
