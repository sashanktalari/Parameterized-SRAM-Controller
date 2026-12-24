# FSM, Arbitration, Reset, and Error Handling Specification

## 1. Controller FSM States (`sram_controller_fsm`)

Encoded with 3-bit `localparam` constants (pure Verilog-2001, synthesizable):

| Encoding | State Name | Purpose |
| :---: | :--- | :--- |
| `3'b000` | `ST_IDLE` | Wait for `rd_req_valid` or `wr_req_valid`; grant via arbiter |
| `3'b001` | `ST_DECODE` | Latch request into `burst_engine`; validate start address and burst boundary |
| `3'b010` | `ST_WR_WAIT_DATA` | Wait for `!wr_fifo_empty` before issuing the current write beat |
| `3'b011` | `ST_WR_ISSUE` | Pop Write FIFO and assert `sram_cs`, `sram_we`, `sram_be`, `sram_wdata`, `sram_addr` |
| `3'b100` | `ST_RD_ISSUE` | Wait for `!rd_fifo_full`, then assert `sram_cs`, `sram_re`, `sram_addr` |
| `3'b101` | `ST_RD_WAIT_LAT` | Wait `READ_LATENCY` cycles until `sram_rvalid`, then push `sram_rdata` into Read FIFO |
| `3'b110` | `ST_DONE` | Pulse `cmd_done = 1` for 1 cycle, update `last_grant`, return to `ST_IDLE` |
| `3'b111` | `ST_ERROR` | Drive `error_valid = 1` and `error_code`, block SRAM writes, recover to `ST_IDLE` |

---

## 2. State Transition Diagram

```mermaid
stateDiagram-v2
    [*] --> ST_IDLE : rst == 1

    ST_IDLE --> ST_DECODE : wr_req_valid || rd_req_valid (arbiter grant)
    ST_DECODE --> ST_ERROR : addr_error || boundary_error || len_error
    ST_DECODE --> ST_WR_WAIT_DATA : valid write & wr_fifo_empty
    ST_DECODE --> ST_WR_ISSUE : valid write & !wr_fifo_empty
    ST_DECODE --> ST_RD_ISSUE : valid read

    ST_WR_WAIT_DATA --> ST_WR_ISSUE : !wr_fifo_empty
    ST_WR_ISSUE --> ST_DONE : last_beat
    ST_WR_ISSUE --> ST_WR_ISSUE : !last_beat & !wr_fifo_empty
    ST_WR_ISSUE --> ST_WR_WAIT_DATA : !last_beat & wr_fifo_empty

    ST_RD_ISSUE --> ST_RD_WAIT_LAT : !rd_fifo_full (SRAM read issued)
    ST_RD_WAIT_LAT --> ST_DONE : sram_rvalid & last_beat
    ST_RD_WAIT_LAT --> ST_RD_ISSUE : sram_rvalid & !last_beat

    ST_DONE --> ST_IDLE : 1 cycle (cmd_done pulse)
    ST_ERROR --> ST_IDLE : 1 cycle (error_valid pulse)
```

> **Beginner Note — Why check `wr_fifo_empty` right inside `ST_DECODE` and `ST_WR_ISSUE`?**
> It avoids wasting an extra bubble cycle whenever write data is already waiting in the FIFO! On a burst write with preloaded data, the controller can issue **1 write beat per clock cycle** (peak throughput).

---

## 3. Arbitration Policy

When **both** `rd_req_valid` and `wr_req_valid` are high in `ST_IDLE`, the arbiter selects exactly one requester (never both simultaneously!):

| `ARB_MODE` | Policy Name | Rule When Both Requested | Starvation Risk |
| :---: | :--- | :--- | :--- |
| `0` *(default)* | **Round-Robin** | If `last_grant == WRITE` → grant `READ`; else grant `WRITE` | **None** (strictly fair alternation) |
| `1` | **Read-Priority** | Always grant `READ` over `WRITE` | Write starvation possible under continuous reads |
| `2` | **Write-Priority** | Always grant `WRITE` over `READ` | Read starvation possible under continuous writes |

- When only one request is asserted, that requester is granted immediately regardless of `ARB_MODE`.
- `last_grant` updates when a transaction finishes (`ST_DONE`) or errors (`ST_ERROR`), ensuring fair turn-taking even after rejected commands.
- `wr_req_ready` and `rd_req_ready` are **mutually exclusive** (at most one is `1` on any clock edge).

---

## 4. Error Codes and Handling

| `error_code` | Name | Trigger Condition | Controller Response |
| :---: | :--- | :--- | :--- |
| `3'b000` | `ERR_NONE` | No error | Normal operation |
| `3'b001` | `ERR_ADDR_OOR` | `start_addr >= SRAM_DEPTH` | Enter `ST_ERROR`; no SRAM access; pulse `error_valid` |
| `3'b010` | `ERR_BURST_BOUNDARY` | `start_addr + (len + 1) > SRAM_DEPTH` | Enter `ST_ERROR`; reject entire burst before issuing beat 0 |
| `3'b011` | `ERR_BURST_LEN` | Configured burst length exceeds `MAX_BURST_LEN` (if wider port used) | Enter `ST_ERROR`; reject command |
| `3'b100` | `ERR_FIFO_OVERFLOW` | Write attempted to full FIFO (internal/protocol fault) | Block overwrite; flag error |
| `3'b101` | `ERR_FIFO_UNDERFLOW` | Read attempted from empty FIFO (internal/protocol fault) | Block pointer underflow; flag error |
| `3'b110` | `ERR_PROTOCOL` | Simultaneous `sram_we && sram_re` or unexpected `sram_rvalid` | Suppress write; flag error |
| `3'b111` | `ERR_RESERVED` | Reserved for future expansion | — |

### Safety Guarantees on Error
1. `sram_we` and `sram_re` are **guaranteed `0`** during `ST_ERROR`.
2. Partial out-of-range bursts are rejected **before beat 0** (atomic validation in `ST_DECODE`), preventing partial memory corruption.
3. On the cycle after `ST_ERROR`, the controller cleanly returns to `ST_IDLE` and is ready to accept the next valid request (**graceful error recovery**).
4. Write FIFO data that was not consumed by a rejected write command remains safely intact or must be flushed by the host/reset — documented carefully in Stage 4.

---

## 5. Reset Behavior (`rst == 1`, Synchronous Active-High)

On `posedge clk` when `rst == 1`:
- FSM state resets to `ST_IDLE`.
- `last_grant` resets to `WRITE` (so first simultaneous tie in Round-Robin grants `READ`, deterministic!).
- `busy = 0`, `cmd_done = 0`, `error_valid = 0`, `error_code = ERR_NONE`, `active_is_write = 0`.
- `sram_cs = 0`, `sram_we = 0`, `sram_re = 0`, `sram_be = 0`.
- Both FIFOs clear `rd_ptr`, `wr_ptr`, `count`, `overflow`, `underflow` (`empty = 1`, `full = 0`).
- `burst_engine` clears `active`, `curr_addr`, `beats_remaining`, and error flags.
- `sram_model` contents are preserved across controller resets.

---

## 6. Stage 4 Implementation & Verification Notes

- Implemented in `rtl/control/sram_controller_fsm.v` using the exact 8 state encodings above plus `lat_cnt` timeout guard (`ERR_PROTOCOL` if `sram_rvalid` never arrives or `sram_addr_err` asserts in `ST_RD_WAIT_LAT`).
- In Stage 4 standalone mode, `ST_WR_ISSUE` and `ST_RD_WAIT_LAT` complete single-beat transactions directly to `ST_DONE`; Stage 5 (`burst_engine`) adds multi-beat looping.
- `ST_ERROR` pulses `error_valid` and `error_code` for 1 cycle and auto-recovers cleanly to `ST_IDLE`.
- Because `sync_fifo` uses synchronous registered `rd_data`, `wr_fifo_rd_en` asserts in `ST_DECODE` (or `ST_WR_WAIT_DATA`) so `{strb, wdata}` is valid during `ST_WR_ISSUE`.
- Note on illegal state recovery: all 8 encodings of the 3-bit state register are assigned; the `default:` branch safely routes any unmapped/X state back to `ST_IDLE`.
- Verified across 3 configurations (`CFG_RR_LAT1`, `CFG_RDPRIO_LAT2`, `CFG_WRPRIO_LAT3`) with real `sram_model` and `sync_fifo`: **195/195 PASS, 0 compiler warnings**.
