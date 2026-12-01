use framework "Foundation"
use scripting additions

on jsonText(value)
    set jsonData to current application's NSJSONSerialization's dataWithJSONObject:value options:0 |error|:(missing value)
    return (current application's NSString's alloc()'s initWithData:jsonData encoding:4) as text
end jsonText

on selectedInbox(accountID)
    tell application id "com.apple.mail"
        set ac to first account whose id is accountID
        repeat with boxName in {"INBOX", "Inbox", "Posta in arrivo", "Boîte de réception", "Posteingang", "Bandeja de entrada"}
            if exists mailbox (contents of boxName) of ac then return mailbox (contents of boxName) of ac
        end repeat
    end tell
    error "Inbox unavailable" number -1728
end selectedInbox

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
                set boxRef to my selectedInbox(item 2 of argv)
                tell application id "com.apple.mail"
                    if operation is "headers" then
                        set n to count messages of boxRef
                        if n > 250 then set n to 250
                        if n > 0 then
                            set msgIDs to id of messages 1 thru n of boxRef
                            set subjects to subject of messages 1 thru n of boxRef
                            set receivedDates to date received of messages 1 thru n of boxRef
                            set nowDate to current date
                            repeat with i from 1 to n
                                set end of resultRows to {|id|:(item i of msgIDs as text), |subject|:(item i of subjects as text), |age|:(nowDate - (item i of receivedDates))}
                            end repeat
                        end if
                    else if operation is "message" then
                        set msgID to item 3 of argv as integer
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
                    end if
                end tell
            end if
        end timeout
        return my jsonText(resultRows)
    on error errText number errCode
        return my jsonText({|failure|:errCode})
    end try
end readmail
