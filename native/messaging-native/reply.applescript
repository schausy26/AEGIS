on run argv
    if (count of argv) is not 1 then error "Invalid arguments"
    set allowedHandle to item 1 of argv
    tell application "Messages"
        set availableAccounts to every account whose service type is iMessage and enabled is true and connection status is connected
        if (count of availableAccounts) is not 1 then error "Expected exactly one connected iMessage account"
        set selectedAccount to item 1 of availableAccounts
        set accountID to id of selectedAccount
        set selectedParticipant to participant id (accountID & ":" & allowedHandle) of selectedAccount
        if (handle of selectedParticipant) is not allowedHandle then error "Participant handle mismatch"
        send "AEGIS ONLINE" to selectedParticipant
    end tell
end run
