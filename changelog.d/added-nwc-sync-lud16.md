- Pricing Studio now sends each NWC connection's Lightning address (`lud16`)
  to Agentic Pay when it syncs NWC connections, read from the connection
  string's optional `lud16=` and normalized. A connection without a valid
  address leaves `lud16` out, so an address set on Agentic Pay is kept. The
  connection string and its secret still never leave the device.
