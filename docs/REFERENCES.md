# Related work: 50 IEEE papers

Found with IEEE Xplore searches on programmable and timing-accurate I/O, precision-timed processors,
bit-banged and multi-protocol serial interfaces, CAN and JTAG controllers, verification of serial-protocol
IP, verification quality, and open-source silicon flows (December 2026). Each entry links to its IEEE Xplore
page. The notes say how the paper relates to this chip; they are based on the paper's title and topic, not
on a full reading. `docs/WRITEUP.md` section 2 cites the most relevant ones as [n].

## A. Programmable and timing-accurate I/O engines (closest to this design)

1. Tuomo Talala, Marko Pakaslahti, Tore Leikanger, et al., "Utilization of Programmable I/O of RP2350 Microcontroller With CMOS SPAD Sensors," *IEEE Sensors Letters*, 2025. https://ieeexplore.ieee.org/document/11125894
   Programmable I/O state machines on the RP2350, the microcontroller on the competition's demo board, used for a sensor interface it has no peripheral for.
2. Zhe Jiang, Neil C. Audsley, "GPIOCP: Timing-accurate general purpose I/O controller for many-core real-time systems," *DATE*, 2017. https://ieeexplore.ieee.org/document/7927099
   A dedicated controller for timing-accurate GPIO, the same goal as this chip's cycle-exact instruction set.
3. Zhe Jiang, Xiaotian Dai, Ran Wei, et al., "NPRC-I/O: An NoC-Based Real-Time I/O System With Reduced Contention and Enhanced Predictability," *IEEE Trans. CAD*, 2023. https://ieeexplore.ieee.org/document/10168011
   Predictable I/O when several agents share it; relevant to keeping four lanes from disturbing each other.
4. John Hui, Kyle J. Edwards, Stephen A. Edwards, "Timestamp Peripherals for Precise Real-Time Programming," *MEMOCODE*, 2023. https://ieeexplore.ieee.org/document/10316219
   Precise I/O timing through peripherals instead of software loops; an alternative to cycle-counted firmware.
5. Shahzad Muzaffar, Ibrahim M. Elfadel, "A Domain-Specific Processor Microarchitecture for Energy-Efficient, Dynamic IoT Communication," *IEEE Trans. VLSI Systems*, 2019. https://ieeexplore.ieee.org/document/8710005
   A processor specialised for communication protocols: the closest architectural relative in a journal.
6. Rajul Bhambay, Dhaval Khandla, Pratheesh Gangadhar, et al., "Multi-vendor encoder position sensing interface using programmable IP based solution," *APEC*, 2025. https://ieeexplore.ieee.org/document/10977078
   One programmable block speaking several vendors' encoder protocols: the "protocol in software" idea applied in industry.
7. Kevin Verniers, Liesbet Van der Perre, Nobby Stevens, "Assessment of a BeagleBone Black High Sampling Rate Digital Waveform Generator," *RSP*, 2018. https://ieeexplore.ieee.org/document/8631998
   Generating precise digital waveforms with the BeagleBone's real-time units.
8. David May, "The XMOS Architecture and XS1 Chips," *IEEE Micro*, 2012. https://ieeexplore.ieee.org/document/6341002
   Hardware threads with deterministic timing and port-based I/O, used to implement interfaces in software; the best-known multi-engine relative of the four-lane design.
9. Richard Dunkley, "Supporting a wide variety of communication protocols using partial dynamic reconfiguration," *IEEE AUTOTESTCON*, 2012. https://ieeexplore.ieee.org/document/6334561
   Many protocols from one device by reloading FPGA logic; this chip reaches the same goal by reloading a program.
10. Richard Dunkley, "Supporting a wide variety of communication protocols using dynamic partial reconfiguration," *IEEE Instrumentation & Measurement Magazine*, 2013. https://ieeexplore.ieee.org/document/6572950
    Magazine version of [9].
11. D. R. Woodward, D. C. Levy, R. G. Harley, "An FPGA based configurable I/O system for AC drive controllers," *ICCD*, 1994. https://ieeexplore.ieee.org/document/331942
    An early configurable I/O subsystem: the idea of retargetable I/O hardware predates microcontroller PIO blocks.

## B. Precision-timed and time-predictable processors

12. Stephen A. Edwards, Edward A. Lee, "The Case for the Precision Timed (PRET) Machine," *DAC*, 2007. https://ieeexplore.ieee.org/document/4261184
    Argues that timing should be part of the instruction-set contract; this chip's one-clock-per-instruction rule and `WAIT n` are a minimal version of that idea.
13. Stephen Craven, Daniel Long, Jason Smith, "Open Source Precision Timed Soft Processor for Cyber Physical System Applications," *ReConFig*, 2010. https://ieeexplore.ieee.org/document/5695347
    An open precision-timed processor.
14. Sidharta Andalam, Partha S. Roop, Alain Girault, "Deterministic, predictable and light-weight multithreading using PRET-C," *DATE*, 2010. https://ieeexplore.ieee.org/document/5457078
    Deterministic concurrency, which the four lanes provide by giving each thread its own hardware.
15. Hadley Siqueira, Marcio Kreutz, "A Simultaneous Multithreading Processor Architecture with Predictable Timing Behavior," *SBESC*, 2018. https://ieeexplore.ieee.org/document/8692010
    Predictable multithreading inside one pipeline; the lanes avoid the problem by not sharing a pipeline.
16. Tulika Mitra, "Time-Predictable Computing by Design: Looking Back, Looking Forward," *DAC*, 2019. https://ieeexplore.ieee.org/document/8806910
    Survey of time-predictable architecture.
17. Zhe Huang, Xingyao Chen, Feng Gao, et al., "Sophon: A Time-Repeatable and Low-Latency Architecture for Embedded Real-Time Systems Based on RISC-V," *IEEE Trans. VLSI Systems*, 2025. https://ieeexplore.ieee.org/document/10678741
    A recent time-repeatable processor.

## C. Protocols in software (bit-banging)

18. Abdullah Yıldız, Deniz İskender, Gülçe Özlü, et al., "Software UART: A Use Case for VSCPU Worst-Case Execution Time Analyzer," *UBMK*, 2019. https://ieeexplore.ieee.org/document/8907220
    A software UART needs worst-case timing analysis on a normal CPU; on this chip the timing is exact by construction.
19. Mark Scheidker, Prawar Poudel, Aleksandar Milenković, "NANDWorks: A Low-Cost Testbed for ONFI-Compatible NAND Flash Experiments," *SoutheastCon*, 2026. https://ieeexplore.ieee.org/document/11476063
    A bit-banged memory-interface test bench: another protocol a programmable pin engine could speak.

## D. Fixed-function multi-protocol controllers (the approach the competition contrasts with)

20. Sneha Sai Raju, Shuo Wu, Nan Wang, "Design and Implementation of a Multi-Protocol Converter Supporting SPI, I2C, and UART Interfaces," *ICICSP*, 2025. https://ieeexplore.ieee.org/document/11338395
21. Mayank Trehan, Pradeep Kumar, Nidhi Gaur, "Design and Analysis of Multi-Protocol Conversion Unit for SPI, I2C and UART," *DICCT*, 2024. https://ieeexplore.ieee.org/document/10533106
22. C. Geetha, Karreppagari Mounika, B. S. Varshitha, et al., "Design and FPGA Implementation of an N-Bit Multi-Protocol Converter Unit for Heterogeneous Serial Communication Systems," *ICSSETES*, 2026. https://ieeexplore.ieee.org/document/11764999
    [20]–[22] build one circuit per protocol and convert between them. This chip's lane links do protocol conversion with firmware, so the set of protocols is not fixed.
23. S. Sreehari, Rajesh Kannan Megalingam, "Design and Implementation of an FPGA-Based Neopixel LED Driver Using Verilog HDL," *ICCPCT*, 2026. https://ieeexplore.ieee.org/document/11654653
    A WS2812 driver as dedicated logic; on this chip it is 19 words of firmware written after the hardware was frozen.

## E. CAN controllers

24. F. C. Carvalho, I. Jansch-Porto, E. P. Freitas, et al., "The TinyCAN: an optimized CAN controller IP for FPGA-based platforms," *ETFA*, 2005. https://ieeexplore.ieee.org/document/1612547
25. P. Dzhelekarski, V. Zerbe, D. Alexiev, "FPGA implementation of bit timing logic of CAN controller," *ISSE*, 2004. https://ieeexplore.ieee.org/document/1490422
26. Tapas Ranjan Jena, Ayas Kanta Swain, Kamalakanta Mahapatra, "A novel bit stuffing technique for Controller Area Network (CAN) protocol," *ICAECT*, 2014. https://ieeexplore.ieee.org/document/6757072
27. Mehmet Ertuğ Afşin, Klaus Werner Schmidt, Ece Güran Schmidt, "A Configurable CAN FD controller: Architecture and implementation," *SIU*, 2017. https://ieeexplore.ieee.org/document/7960476
28. Ashutosh D. Jadhav, Deepti Khurge, "An FPGA-Based CAN-FD Controller Compliant with ISO 11898-1 for Automotive Networks," *ICCUBEA*, 2026. https://ieeexplore.ieee.org/document/11702407
29. Kattamuri Sai Pullaji Saaketh, Inuganti Nagendra Sathwik, Menda Durga Abiram, et al., "Design and Implementation of Reusable CAN Protocol IP Cores," *VLSI SATA*, 2026. https://ieeexplore.ieee.org/document/11610520
    [24]–[29] implement bit timing, bit stuffing and CRC in dedicated logic. `firmware/can.s` does stuffing and CRC-15 in 54 words with a general CRC unit, and its test checks every edge against the bit grid.

## F. JTAG and debug

30. "IEEE Standard for Test Access Port and Boundary-Scan Architecture," *IEEE Std 1149.1-2013*. https://ieeexplore.ieee.org/document/6515989
    The standard the JTAG firmware and the TAP model in `dv/jtag_tap_model.sv` follow.
31. A. T. Dahbura, M. U. Uyar, C. W. Yau, "An optimal test sequence for the JTAG/IEEE P1149.1 test access port controller," *International Test Conference*, 1989. https://ieeexplore.ieee.org/document/82277
    Systematic test sequences for the TAP state machine; a direction for testing the TAP model itself.
32. D. Stang, R. Dandapani, "An implementation of IEEE 1149.1 to avoid timing violations and other practical in-compliance improvements," *International Test Conference*, 2002. https://ieeexplore.ieee.org/document/1041827
    Practical TAP timing issues, relevant to where the probe firmware samples TDO.
33. Geethashree A, Pavan, Pruthvi Chidanand Bastwade, et al., "Design and Integration of IEEE 1149.1 JTAG Debug Architecture with a 32-bit RISC-V Processor," *ICWITE*, 2026. https://ieeexplore.ieee.org/document/11764819
    A JTAG target on a small processor: the kind of device the JTAG firmware is meant to talk to.

## G. Verification of serial-protocol IP

34. Wei Ni, Xiaotian Wang, "Functional coverage-driven UVM-based UART IP verification," *ASICON*, 2015. https://ieeexplore.ieee.org/document/7517188
35. Nishant Sahay, Sachin Gajjar, "Design and UVM based Verification of UART, SPI, and I2C Protocols," *ICOSEC*, 2024. https://ieeexplore.ieee.org/document/10722196
36. Lakshmi Manasa Kappaganthu, M. Durga Prakash, Avinash Yadlapati, "I2C protocol and its clock stretching verification using system verilog and UVM," *ICICCT*, 2017. https://ieeexplore.ieee.org/document/7975245
    Clock stretching as a verification target: the gap this project's write-up lists, now closed by a stretching slave model.
37. Mangu Venkata Krishna Kalyan, Mukka Vineeth, Sriram Rajagopalan, "Robust Modular UVM Framework for Peripheral Verification," *INDICON*, 2024. https://ieeexplore.ieee.org/document/10958262
38. Suchir Gupta, Navnish Kumar, Amit Sharma, "Simulation to Silicon: A Unified Concurrency Abstraction for Portable Verification Testbenches," *IEEE Access*, 2026. https://ieeexplore.ieee.org/document/11629112
    Testbenches that carry over from simulation to silicon, like the cocotb tests here that run on RTL and on the routed netlist.
    [34], [35] and [37] use coverage-driven UVM; this project uses independent protocol models, constrained-random stimulus, assertions and mutation checks instead, and lists functional coverage as future work.

## H. Verification quality: mutation analysis, fuzzing, gate-level simulation

39. Youssef Serrestou, Vincent Beroulle, Chantal Robach, "Impact of hardware emulation on the verification quality improvement," *VLSI-SoC*, 2007. https://ieeexplore.ieee.org/document/4402501
    Mutation testing to measure and improve functional verification quality.
40. Nicole Fern, Kwang-Ting Cheng, "Mining mutation testing simulation traces for security and testbench debugging," *ICCAD*, 2017. https://ieeexplore.ieee.org/document/8203847
41. Harsh Bhargav, Vineesh Vs, Binod Kumar, et al., "Enhancing Testbench Quality via Genetic Algorithm," *MWSCAS*, 2021. https://ieeexplore.ieee.org/document/9531876
42. Deepak Narayan Gadde, Aman Kumar, Djones Lettnin, et al., "FuzzWiz - Fuzzing Framework for Efficient Hardware Coverage," *ISETC*, 2024. https://ieeexplore.ieee.org/document/10797245
43. Debapriya Chatterjee, Andrew DeOrio, Valeria Bertacco, "GCS: High-performance gate-level simulation with GPGPUs," *DATE*, 2009. https://ieeexplore.ieee.org/document/5090871
    [39]–[41] motivate the mutation checks used here (a one-clock WAIT change, a wrong CRC polynomial, a one-clock WS2812 refill change); [43] is about the cost of the gate-level simulation this project runs in CI.

## I. Open-source silicon flows

44. Tutu Ajayi, Vidya A. Chhabria, Mateus Fogaça, et al., "Toward an Open-Source Digital Flow: First Learnings from the OpenROAD Project," *DAC*, 2019. https://ieeexplore.ieee.org/document/8806957
45. Mohamed Shalan, Tim Edwards, "Building OpenLANE: A 130nm OpenROAD-based Tapeout-Proven Flow," *ICCAD*, 2020. https://ieeexplore.ieee.org/document/9256623
46. R. Timothy Edwards, Mohamed Shalan, Mohamed Kassem, "Real Silicon Using Open-Source EDA," *IEEE Design & Test*, 2021. https://ieeexplore.ieee.org/document/9336682
47. Sherief Reda, "Overview of the OpenROAD Digital Design Flow from RTL to GDS," *VLSI-DAT*, 2020. https://ieeexplore.ieee.org/document/9196319
48. Tim Ansell, Mehdi Saligane, "The Missing Pieces of Open Design Enablement: A Recent History of Google Efforts," *ICCAD*, 2020. https://ieeexplore.ieee.org/document/9256818
49. Purav Bhatt, Dharmik Joshi, Shrikant Jadhav, "RTL to GDS Implementation and Verification of UART using UVM and OpenROAD," *CCWC*, 2024. https://ieeexplore.ieee.org/document/10427771
50. Daniel Hofman, Josip Knezović, Branimir Malnar, et al., "Streamlined Risc-V Processor Tapeout with Open-Source Electronic Design Automation and Multi-Project Wafer Services," *SpliTech*, 2026. https://ieeexplore.ieee.org/document/11685537
    [44]–[50] describe the open flow (OpenROAD, OpenLane/LibreLane) and multi-project shuttles that Tiny Tapeout and this chip are built on.
