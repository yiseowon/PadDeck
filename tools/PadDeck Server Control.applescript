set agentLabel to "dev.codex.PadDeckAgent"
set plistPath to POSIX path of (path to home folder) & "Library/LaunchAgents/" & agentLabel & ".plist"
set userID to do shell script "id -u"

set pickedAction to button returned of (display dialog "PadDeck Mac server" buttons {"Stop", "Restart", "Start"} default button "Restart" with title "PadDeck Server")

if pickedAction is "Start" then
	do shell script "launchctl bootstrap gui/" & userID & " " & quoted form of plistPath & " >/dev/null 2>&1 || true; launchctl kickstart -k gui/" & userID & "/" & agentLabel
	display notification "PadDeck server started" with title "PadDeck"
else if pickedAction is "Stop" then
	do shell script "launchctl bootout gui/" & userID & " " & quoted form of plistPath & " >/dev/null 2>&1 || launchctl remove " & agentLabel & " >/dev/null 2>&1 || true"
	display notification "PadDeck server stopped" with title "PadDeck"
else
	do shell script "launchctl bootout gui/" & userID & " " & quoted form of plistPath & " >/dev/null 2>&1 || true; launchctl bootstrap gui/" & userID & " " & quoted form of plistPath & " >/dev/null 2>&1 || true; launchctl kickstart -k gui/" & userID & "/" & agentLabel
	display notification "PadDeck server restarted" with title "PadDeck"
end if
