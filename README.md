# MediasoupElixir
[![Hex.pm version](https://img.shields.io/hexpm/v/mediasoup_elixir.svg)](https://hex.pm/packages/mediasoup_elixir)

[Mediasoup](https://mediasoup.org/) port for Elixir

## Installation
### Requirement for development
  * [Rust](https://www.rust-lang.org/)
  * `make`, `python3-pip` and `c/c++ compilers` for build for mediasoup

### Fuzzing

The targets in `fuzz/` run with [kabeam](https://hex.pm/packages/kabeam). They check that invalid options and packets do not end a worker, router, transport or the VM, and that every call gets an answer.

```sh
MIX_ENV=test mix fuzz.run --all --isolate --keep-going --max-time 60
```

`mix test` replays the inputs in `fuzz/artifacts/`, so commit those of the bugs that you fix.

The code in the NIF does not count as coverage, so kabeam is only guided by the Elixir side.
