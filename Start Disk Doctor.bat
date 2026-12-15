@echo off
title Disk Doctor
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0DiskDoctor.ps1"
