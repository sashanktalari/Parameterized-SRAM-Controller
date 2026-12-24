# Architecture, State, Sequence, and Timing Diagrams

All diagrams in this file match the **actual verified RTL** (`sram_controller_top.v`, `burst_engine.v`, `sram_controller_fsm.v`, `sync_fifo.v`, and external `sram_model.v`) as verified in Stages 2–8.

---

## 1. Complete System Block Diagram

```mermaid
flowchart LR
    subgraph HOST["Host / Bus Master (or Testbench)"]
        CMD["Burst Command\ncmd_valid / cmd_ready\ncmd_is_write / cmd_addr / cmd_len"]
        WDATA["Write Data Stream\nwr_data_valid / wr_data_ready\nwr_data / wr_strb"]
        RDATA["Read Data Stream\nrd_data_valid / rd_data_ready\nrd_data"]
        STAT["Status & Debug\nbusy / burst_done / burst_error\nerror_code / fsm_state / burst_state"]
    end

    subgraph TOP["sram_controller_top (Synthesizable Verilog-2001)"]
        BURST["u_burst : burst_engine\n(Stage 5)"]
        WFIFO["u_wr_fifo : sync_fifo\nwidth = DATA_WIDTH + BYTE_EN_W"]
        RFIFO["u_rd_fifo : sync_fifo\nwidth = DATA_WIDTH"]
        ADAPT["rd_out_valid_r\n1-bit AXI-Stream Adapter"]
        FSM["u_fsm : sram_controller_fsm\n(Stage 4, 8-State Arbiter/FSM)"]
    end

    subgraph MEM["External Memory (Outside Controller)"]
        SRAM["sram_model (Stage 2)\nSingle-Port Sync SRAM\nByte Enables + READ_LATENCY"]
    end

    CMD --> BURST
    WDATA --> BURST
    BURST -->|"{wr_strb, wr_data}"| WFIFO
    BURST -->|"fsm_wr/rd_req_*"| FSM
    WFIFO -->|"wr_fifo_rd_data / empty"| FSM
    FSM -->|"sram_cs / we / re / addr / wdata / be"| SRAM
    SRAM -->|"sram_rdata / rvalid / addr_err"| FSM
    FSM -->|"rd_fifo_wr_en / wr_data"| RFIFO
    RFIFO -->|"rd_data / empty"| ADAPT
    ADAPT --> RDATA
    BURST --> STAT
    FSM --> STAT
```

---

## 2. Internal Module Connection Diagram (`sram_controller_top`)

```mermaid
flowchart TB
    TOP_IN["Top-Level Host Inputs\nclk, rst, cmd_*, wr_data*, rd_data_ready"] --> BURST["u_burst (burst_engine)"]
    BURST -->|"wr_fifo_wr_en, wr_fifo_wr_data"| WF["u_wr_fifo (sync_fifo)"]
    WF -->|"wr_fifo_full -> wr_data_ready"| BURST
    WF -->|"wr_fifo_rd_data, wr_fifo_empty"| FSM["u_fsm (sram_controller_fsm)"]
    FSM -->|"wr_fifo_rd_en"| WF
    BURST <-->|"fsm_wr_req_*, fsm_rd_req_*\nfsm_cmd_done, fsm_error_*"| FSM
    FSM -->|"rd_fifo_wr_en, rd_fifo_wr_data"| RF["u_rd_fifo (sync_fifo)"]
    RF -->|"rd_fifo_full"| FSM
    RF -->|"rd_fifo_rd_data, rd_fifo_empty"| AD["rd_out_valid_r logic"]
    AD -->|"rd_fifo_rd_en = !empty && (!valid_r || ready)"| RF
    AD --> TOP_OUT["rd_data_valid, rd_data"]
    FSM <-->|"sram_cs, we, re, addr, wdata, be\nsram_rdata, sram_rvalid, sram_addr_err"| EXT["External SRAM Macro / sram_model"]
```

---

## 3. Write Data Path

```mermaid
flowchart LR
    H["Host\nwr_data + wr_strb\nwr_data_valid"] --> B["u_burst\nPacks {wr_strb, wr_data}\nwr_data_ready = !wr_fifo_full"]
    B -->|"wr_fifo_wr_en"| WF["u_wr_fifo\nSynchronous Write FIFO\n(mem[] width = DATA+BE)"]
    WF -->|"Popped in ST_DECODE\nor ST_WR_WAIT_DATA"| F["u_fsm\nUnpacks in ST_WR_ISSUE\nsram_wdata / sram_be"]
    F -->|"sram_cs && sram_we"| S["External sram_model\nUpdates enabled byte lanes"]
```

---

## 4. Read Data Path (with `rd_out_valid_r` Adapter)

```mermaid
flowchart LR
    S["External sram_model\nREAD_LATENCY pipeline\nsram_rdata + sram_rvalid"] --> F["u_fsm\nChecks !rd_fifo_full before\nasserting sram_re"]
    F -->|"rd_fifo_wr_en"| RF["u_rd_fifo\nSynchronous Read FIFO\n1-cycle reg rd_data"]
    RF -->|"rd_fifo_rd_en =\n!empty && (!rd_out_valid_r || rd_data_ready)"| A["rd_out_valid_r\n1-bit tracker"]
    A -->|"Holds data safely when\nrd_data_ready == 0"| H["Host\nrd_data_valid / rd_data"]
```

---

## 5. FSM State Diagrams

### 5.1 Stage 4 Controller FSM (`sram_controller_fsm`)

```mermaid
stateDiagram-v2
    [*] --> ST_IDLE : rst == 1

    ST_IDLE --> ST_DECODE : grant_wr || grant_rd
    ST_DECODE --> ST_ERROR : !addr_in_range (ERR_ADDR_OOR)
    ST_DECODE --> ST_WR_ISSUE : write && !wr_fifo_empty (pop FIFO)
    ST_DECODE --> ST_WR_WAIT_DATA : write && wr_fifo_empty
    ST_DECODE --> ST_RD_ISSUE : read

    ST_WR_WAIT_DATA --> ST_WR_ISSUE : !wr_fifo_empty (pop FIFO)
    ST_WR_ISSUE --> ST_DONE : drive sram_cs & sram_we

    ST_RD_ISSUE --> ST_RD_WAIT_LAT : !rd_fifo_full (drive sram_cs & sram_re)
    ST_RD_WAIT_LAT --> ST_ERROR : sram_addr_err || timeout (ERR_PROTOCOL)
    ST_RD_WAIT_LAT --> ST_DONE : sram_rvalid (push to u_rd_fifo)

    ST_DONE --> ST_IDLE : 1-cyc cmd_done pulse
    ST_ERROR --> ST_IDLE : 1-cyc error_valid pulse
```

### 5.2 Stage 5 Burst Engine FSM (`burst_engine`)

```mermaid
stateDiagram-v2
    [*] --> BST_IDLE : rst == 1

    BST_IDLE --> BST_VALIDATE : cmd_valid (latch addr, len+1, is_write)
    BST_VALIDATE --> BST_ERROR : len_err || addr_err || bnd_err
    BST_VALIDATE --> BST_ISSUE : valid burst

    BST_ISSUE --> BST_WAIT_DONE : fsm_wr_req_ready || fsm_rd_req_ready
    BST_WAIT_DONE --> BST_ERROR : fsm_error_valid
    BST_WAIT_DONE --> BST_DONE : fsm_cmd_done && beats_rem == 1
    BST_WAIT_DONE --> BST_ISSUE : fsm_cmd_done && beats_rem > 1 (addr+1)

    BST_DONE --> BST_IDLE : 1-cyc burst_done pulse
    BST_ERROR --> BST_IDLE : 1-cyc burst_error pulse
```

---

## 6. Burst Transaction Sequence (Example: 4-Beat Write + 4-Beat Read)

```mermaid
sequenceDiagram
    participant Host
    participant Burst as u_burst
    participant WF as u_wr_fifo
    participant FSM as u_fsm
    participant SRAM as sram_model
    participant RF as u_rd_fifo

    Host->>Burst: cmd_valid=1 (WR, addr=A, len=3) + beat 0
    Burst->>WF: push {strb0, data0}
    Note over Burst: BST_VALIDATE checks len, addr, addr+4 <= MEM_DEPTH
    loop Beats 0..3 (4 cycles/beat steady-state)
        Burst->>FSM: fsm_wr_req_valid=1, addr=A+i
        FSM->>WF: wr_fifo_rd_en=1 (pop beat i)
        FSM->>SRAM: sram_cs=1, sram_we=1, addr=A+i
        FSM-->>Burst: fsm_cmd_done=1
    end
    Burst-->>Host: burst_done=1 (1 cycle, total = 18 cyc)

    Host->>Burst: cmd_valid=1 (RD, addr=A, len=3)
    loop Beats 0..3 (4 + READ_LATENCY cycles/beat)
        Burst->>FSM: fsm_rd_req_valid=1, addr=A+i
        FSM->>SRAM: sram_cs=1, sram_re=1, addr=A+i
        SRAM-->>FSM: sram_rvalid=1, sram_rdata (after L cycles)
        FSM->>RF: rd_fifo_wr_en=1
        RF-->>Host: rd_data_valid=1 (via rd_out_valid_r)
        FSM-->>Burst: fsm_cmd_done=1
    end
    Burst-->>Host: burst_done=1 (1 cycle; total = 23/27/31 cyc for L=1/2/3)
```

---

## 7. Reset and Error-Recovery Flow

```mermaid
flowchart TD
    ERR["Command / Burst Error"] --> TYPE{"When detected?"}
    TYPE -->|"Pre-beat\n(BST_VALIDATE)"| PRE["ERR_BURST_LEN / ERR_ADDR_OOR /\nERR_BURST_BOUNDARY\n0 SRAM accesses performed"]
    PRE --> PULSE["burst_error = 1 (1 cycle)\nerror_code valid"]
    PULSE --> AUTO["Auto-recovers to BST_IDLE\ncmd_ready = 1 next cycle"]

    TYPE -->|"Mid-burst\n(ST_RD_WAIT_LAT)"| MID["ERR_PROTOCOL (sram_addr_err\nor latency timeout)\nHalts remaining beats"]
    MID --> STALE["Note: unread beat(s) may remain\nin rd_out_valid_r / u_rd_fifo\n(sync_fifo has no separate flush port)"]
    STALE --> RST["Host asserts active-high sync rst\nClears u_burst, u_fsm, u_wr_fifo,\nu_rd_fifo, rd_out_valid_r"]
    RST --> SAFE["Committed SRAM writes PRESERVED\nUncommitted writes ABORTED\nController ready for next command"]
```

---

## 8. Key Timing Diagrams (Text Waveforms)

### 8.1 Synchronous FIFO (`sync_fifo`) — 1-Cycle Registered Read
```text
Cycle:      0     1     2     3     4
clk:      __|‾|__|‾|__|‾|__|‾|__|‾|__
wr_en:    ____|‾‾‾‾‾|_________________   (push D0 on edge 1)
rd_en:    __________|‾‾‾‾‾|___________   (pop D0 on edge 2)
occupancy:  0  |  1  |  0  |  0  |  0
rd_data:   prev | prev |  D0  |  D0  |  D0  (appears after edge 2)
```

### 8.2 Write Burst Steady-State Cadence (Preloaded Data, `4 cycles/beat`)
```text
Cycle:      0        1        2        3        4        5        6
burst:    IDLE  | VALIDATE |  ISSUE  |  WAIT  |  WAIT  |  WAIT  |  ISSUE
fsm:      IDLE  |   IDLE   |  IDLE   | DECODE | WR_ISS |  DONE  |  IDLE
sram_we:  0     |    0     |   0     |   0    |   1    |   0    |   0
```
*Result verified in Stage 8:* `WR_1 = 6 cyc`, `WR_4 = 18 cyc`, `WR_8 = 34 cyc`, `WR_16 = 66 cyc` (`2 + 4 × N`).

### 8.3 Read Burst Steady-State Cadence (`4 + READ_LATENCY cycles/beat`)
```text
For READ_LATENCY = 1:
Cycle:      0        1        2        3        4        5        6        7
burst:    IDLE  | VALIDATE |  ISSUE  |  WAIT  |  WAIT  |  WAIT  |  WAIT  |  DONE
fsm:      IDLE  |   IDLE   |  IDLE   | DECODE | RD_ISS | RD_WLT |  DONE  |  IDLE
sram_re:  0     |    0     |   0     |   0    |   1    |   0    |   0    |   0
rvalid:   0     |    0     |   0     |   0    |   0    |   1    |   0    |   0
```
*Result verified in Stage 8:* `RD_16 = 83 cyc` (`LAT=1`), `99 cyc` (`LAT=2`), `115 cyc` (`LAT=3`), matching `3 + (4 + READ_LATENCY) × N`.
