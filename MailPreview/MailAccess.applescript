use framework "Foundation"
use scripting additions

on jsonText(value)
    set jsonData to current application's NSJSONSerialization's dataWithJSONObject:value options:0 |error|:(missing value)
    return (current application's NSString's alloc()'s initWithData:jsonData encoding:4) as text
end jsonText

on mailboxPaths(parentRef, prefix)
    set resultPaths to {}
    tell application id "com.apple.mail" to set childrenNames to name of mailboxes of parentRef
    repeat with childName in childrenNames
        set boxName to contents of childName
        set childPath to prefix & {boxName}
        set end of resultPaths to childPath
        tell application id "com.apple.mail" to set childRef to mailbox boxName of parentRef
        set descendants to my mailboxPaths(childRef, childPath)
        set resultPaths to resultPaths & descendants
    end repeat
    return resultPaths
end mailboxPaths

on resolveMailbox(ac, components)
    set parentRef to ac
    repeat with component in components
        tell application id "com.apple.mail" to set parentRef to mailbox (contents of component) of parentRef
    end repeat
    return parentRef
end resolveMailbox

on scanHeaders(boxRef, startDate, endDate)
    tell application id "com.apple.mail"
        repeat 2 times
            set msgIDs to id of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            if (count msgIDs) = 0 then return {}
            set subjects to subject of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            set receivedDates to date received of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            set identities to message id of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            set finalIDs to id of (messages of boxRef whose date received ≥ startDate and date received < endDate)
            set n to count msgIDs
            if msgIDs = finalIDs and (count subjects) = n and (count receivedDates) = n and (count identities) = n then
                set rows to {}
                set nowDate to current date
                repeat with i from 1 to n
                    set identity to item i of identities
                    if identity is missing value then set identity to ""
                    set title to item i of subjects
                    if title is missing value then set title to ""
                    set end of rows to {|id|:(item i of msgIDs as text), |identity|:(identity as text), |subject|:(title as text), |age|:(nowDate - (item i of receivedDates))}
                end repeat
                return rows
            end if
        end repeat
    end tell
    error "Mailbox changed during discovery" number -27010
end scanHeaders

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
                        set end of resultRows to {|id|:(id of ac as text), |name|:(name of ac as text), |address|:displayAddress}
                    end repeat
                end tell
            else
                set accountID to item 2 of argv
                tell application id "com.apple.mail" to set ac to first account whose id is accountID
                if operation is "mailboxes" then
                    set resultRows to my mailboxPaths(ac, {})
                else if operation is "headers" then
                    set boxRef to my resolveMailbox(ac, items 5 thru -1 of argv)
                    set dateFrom to (current application's NSDate's dateWithTimeIntervalSince1970:(item 3 of argv as real)) as date
                    set dateUntil to (current application's NSDate's dateWithTimeIntervalSince1970:(item 4 of argv as real)) as date
                    set resultRows to my scanHeaders(boxRef, dateFrom, dateUntil)
                else if operation is "message" then
                    set boxRef to my resolveMailbox(ac, items 4 thru -1 of argv)
                    set msgID to item 3 of argv as integer
                    tell application id "com.apple.mail"
                        set m to first message of boxRef whose id is msgID
                        set messageSubject to subject of m as text
                        set messageSender to sender of m as text
                        set bodyText to content of m as text
                        set hasInvoice to false
                        repeat with att in mail attachments of m
                            set fileName to name of att as text
                            ignoring case and diacriticals
                                if fileName ends with ".pdf" and (fileName contains "invoice" or fileName contains "receipt" or fileName contains "fattur" or fileName contains "ricevut" or fileName contains "factur" or fileName contains "reçu" or fileName contains "bill" or fileName contains "rechnung") then set hasInvoice to true
                            end ignoring
                        end repeat
                        set rawSource to ""
                        if hasInvoice and (message size of m) < 8000000 then set rawSource to source of m as text
                        set resultRows to {|subject|:messageSubject, |sender|:messageSender, |body|:bodyText, |source|:rawSource}
                    end tell
                end if
            end if
        end timeout
        return my jsonText(resultRows)
    on error errText number errCode
        return my jsonText({|failure|:errCode})
    end try
end readmail
