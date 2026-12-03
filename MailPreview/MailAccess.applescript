use framework "Foundation"
use scripting additions

on jsonText(value)
    set jsonData to current application's NSJSONSerialization's dataWithJSONObject:value options:0 |error|:(missing value)
    return (current application's NSString's alloc()'s initWithData:jsonData encoding:4) as text
end jsonText

-- Keep Mail's object specifiers in this reader instance. A mailbox's display
-- name can differ from its scripted address, particularly for Gmail labels.
property folderRefs : {}
property catalogAccount : missing value
property unavailableFolders : 0

on collectFolders(parentRef, prefix)
    set rows to {}
    try
        tell application id "com.apple.mail" to set children to get every mailbox of parentRef
    on error errText number errCode
        if errCode is not -1728 or prefix is {} then error errText number errCode
        set my unavailableFolders to (my unavailableFolders) + 1
        return rows
    end try
    repeat with child in children
        set boxRef to contents of child
        try
            tell application id "com.apple.mail" to set boxName to name of boxRef as text
            set childPath to prefix & {boxName}
            set end of my folderRefs to boxRef
            set end of rows to {|path|:childPath, |handle|:(count my folderRefs)}
            set rows to rows & my collectFolders(boxRef, childPath)
        on error errText number errCode
            if errCode is not -1728 then error errText number errCode
            set my unavailableFolders to (my unavailableFolders) + 1
        end try
    end repeat
    return rows
end collectFolders

on catalogMailbox(accountID, handleValue)
    set n to handleValue as integer
    if accountID is not my catalogAccount or n < 1 or n > (count my folderRefs) then error "Refresh folders" number -27011
    return item n of my folderRefs
end catalogMailbox

on scanHeaders(boxRef, startDate, endDate)
    tell application id "com.apple.mail"
        repeat 2 times
            set msgIDs to id of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            if (count msgIDs) = 0 then return {}
            set subjects to subject of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            set receivedDates to date received of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            set identities to message id of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            set senders to sender of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            set finalIDs to id of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            set n to count msgIDs
            if msgIDs = finalIDs and (count subjects) = n and (count receivedDates) = n and (count identities) = n and (count senders) = n then
                set rows to {}
                set nowDate to current date
                repeat with i from 1 to n
                    set identity to item i of identities
                    if identity is missing value then set identity to ""
                    set title to item i of subjects
                    if title is missing value then set title to ""
                    set fromHeader to item i of senders
                    if fromHeader is missing value then set fromHeader to ""
                    set end of rows to {|id|:(item i of msgIDs as text), |identity|:(identity as text), |subject|:(title as text), |sender|:(fromHeader as text), |age|:(nowDate - (item i of receivedDates))}
                end repeat
                return rows
            end if
        end repeat
    end tell
    error "Mailbox changed during discovery" number -27010
end scanHeaders

on scanSenderHeaders(boxRef, startDate, endDate, senderFilter)
    tell application id "com.apple.mail"
        repeat 2 times
            set msgIDs to id of (messages of boxRef whose date received ≥ startDate and date received < endDate and sender contains senderFilter)
            if (count msgIDs) = 0 then return {}
            set subjects to subject of (messages of boxRef whose date received ≥ startDate and date received < endDate and sender contains senderFilter)
            set receivedDates to date received of (messages of boxRef whose date received ≥ startDate and date received < endDate and sender contains senderFilter)
            set identities to message id of (messages of boxRef whose date received ≥ startDate and date received < endDate and sender contains senderFilter)
            set senders to sender of (messages of boxRef whose date received ≥ startDate and date received < endDate and sender contains senderFilter)
            set finalIDs to id of (messages of boxRef whose date received ≥ startDate and date received < endDate and sender contains senderFilter)
            set n to count msgIDs
            if msgIDs = finalIDs and (count subjects) = n and (count receivedDates) = n and (count identities) = n and (count senders) = n then
                set rows to {}
                set nowDate to current date
                repeat with i from 1 to n
                    set identity to item i of identities
                    if identity is missing value then set identity to ""
                    set title to item i of subjects
                    if title is missing value then set title to ""
                    set fromHeader to item i of senders
                    if fromHeader is missing value then set fromHeader to ""
                    set end of rows to {|id|:(item i of msgIDs as text), |identity|:(identity as text), |subject|:(title as text), |sender|:(fromHeader as text), |age|:(nowDate - (item i of receivedDates))}
                end repeat
                return rows
            end if
        end repeat
    end tell
    error "Mailbox changed during discovery" number -27010
end scanSenderHeaders

on readmail(argv)
    try
        set operation to item 1 of argv
        set resultRows to {}
        with timeout of 45 seconds
            if operation is "accounts" then
                tell application id "com.apple.mail"
                    repeat with ac in accounts
                        set addresses to email addresses of ac
                        set displayAddress to ""
                        if (count addresses) > 0 then set displayAddress to (item 1 of addresses) as text
                        set ownerName to ""
                        try
                            set fullName to full name of ac
                            if fullName is not missing value then set ownerName to fullName as text
                        end try
                        set end of resultRows to {|id|:(id of ac as text), |name|:(name of ac as text), |address|:displayAddress, |fullName|:ownerName}
                    end repeat
                end tell
            else
                set accountID to item 2 of argv
                if operation is "mailboxes" then
                    set my catalogAccount to accountID
                    set my folderRefs to {}
                    set my unavailableFolders to 0
                    tell application id "com.apple.mail" to set ac to first account whose id is accountID
                    set folders to my collectFolders(ac, {})
                    set resultRows to {|folders|:folders, |unavailable|:(my unavailableFolders)}
                else if operation is "checkFolders" then
                    repeat with rawHandle in (items 3 thru -1 of argv)
                        set boxRef to my catalogMailbox(accountID, contents of rawHandle)
                        tell application id "com.apple.mail" to set end of resultRows to name of boxRef as text
                    end repeat
                else if operation is "headers" then
                    set boxRef to my catalogMailbox(accountID, item 5 of argv)
                    set dateFrom to (current application's NSDate's dateWithTimeIntervalSince1970:(item 3 of argv as real)) as date
                    set dateUntil to (current application's NSDate's dateWithTimeIntervalSince1970:(item 4 of argv as real)) as date
                    set resultRows to my scanHeaders(boxRef, dateFrom, dateUntil)
                else if operation is "senderHeaders" then
                    set boxRef to my catalogMailbox(accountID, item 5 of argv)
                    set dateFrom to (current application's NSDate's dateWithTimeIntervalSince1970:(item 3 of argv as real)) as date
                    set dateUntil to (current application's NSDate's dateWithTimeIntervalSince1970:(item 4 of argv as real)) as date
                    set senderFilter to item 6 of argv as text
                    set resultRows to my scanSenderHeaders(boxRef, dateFrom, dateUntil, senderFilter)
                else if operation is "message" then
                    set boxRef to my catalogMailbox(accountID, item 4 of argv)
                    set msgID to item 3 of argv as integer
                    tell application id "com.apple.mail"
                        set m to first message of boxRef whose id is msgID
                        set messageSubject to subject of m as text
                        set messageSender to sender of m as text
                        set internetID to ""
                        try
                            set fetchedID to message id of m
                            if fetchedID is not missing value then set internetID to fetchedID as text
                        end try
                        set bodyText to content of m as text
                        set hasInvoice to false
                        repeat with att in mail attachments of m
                            set fileName to name of att as text
                            ignoring case and diacriticals
                                if fileName ends with ".pdf" and (fileName contains "invoice" or fileName contains "receipt" or fileName contains "fattur" or fileName contains "ricevut" or fileName contains "factur" or fileName contains "reçu" or fileName contains "bill" or fileName contains "rechnung" or fileName contains "contract" or fileName contains "contrat" or fileName contains "vereinbarung" or fileName contains "overeenkomst" or fileName contains "lidmaatschap" or fileName contains "membership" or fileName contains "abbonament" or fileName contains "abonnement" or fileName contains "fatura" or fileName contains "factuur" or fileName contains "recibo" or fileName contains "quittung" or fileName contains "vertrag" or fileName contains "mitgliedschaft" or fileName contains "mandat") then set hasInvoice to true
                            end ignoring
                        end repeat
                        set rawSource to ""
                        if hasInvoice and (message size of m) < 8000000 then set rawSource to source of m as text
                        set resultRows to {|subject|:messageSubject, |sender|:messageSender, |body|:bodyText, |source|:rawSource, |internetMessageID|:internetID}
                    end tell
                end if
            end if
        end timeout
        return my jsonText(resultRows)
    on error errText number errCode
        return my jsonText({|failure|:errCode})
    end try
end readmail
