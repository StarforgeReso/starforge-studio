local function reverseFacialIdConversion(emoteId)
  local cameraData = Z.DataMgr.Get("camerasys_data")
  local gender = cameraData:GetGender()
  if not gender then
    return
  end
  local emoteTableMgr = Z.TableMgr.GetTable("EmoteTableMgr")

  for _, emoteCfg in pairs(emoteTableMgr.GetDatas()) do
    local tempFacialId
    if gender == Z.PbEnum("EGender", "GenderMale") then
      tempFacialId = emoteCfg.FaceDataId[1]
    else
      tempFacialId = emoteCfg.FaceDataId[2]
    end
    if tempFacialId == emoteId then
      return emoteCfg.Id
    end
  end
  return
end

return {
  ReverseFacialIdConversion = reverseFacialIdConversion,
}