@echo off
title StarForge Full PC Master Optimizer (Ryzen 9 5900X + RTX 5060)
echo Requesting Administrator privileges (UAC) to apply the reversible StarForge PC Master Plan...
set "SCRIPT_DIR=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -Wait -ArgumentList ('-NoExit -NoProfile -ExecutionPolicy Bypass -File \"{0}StarForge_PC_Boost.ps1\" -ApplyFullMasterPlan -LiveBoost' -f $env:SCRIPT_DIR)"
