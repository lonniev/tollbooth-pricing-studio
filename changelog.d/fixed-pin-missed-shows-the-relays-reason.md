- When a reply misses the courier's relay, "DM Pin Missed" and the send error
  now give that relay's own reason for each message format. Before, they said
  "relay did not acknowledge the event" whenever any other relay took it.
- A relay that hangs up before answering is reported as "connection closed",
  not as a 30-second timeout.
