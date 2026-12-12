// CPU worker for the Pearl V4 regtest: mines one job with Pearl's own CPU prover.
// Usage: worker <header-hex-without-proof-commitment> <parent-header-hex>
// Prints the sealed header and the version-prefixed certificate, one per line.
package main

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"os"

	"github.com/pearl-research-labs/pearl/node/wire"
	"github.com/pearl-research-labs/pearl/node/zkpow"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func parse(s string) *wire.BlockHeader {
	b, err := hex.DecodeString(s)
	check(err)
	var h wire.BlockHeader
	check(h.Deserialize(bytes.NewReader(b)))
	return &h
}

func main() {
	header := parse(os.Args[1] + fmt.Sprintf("%064x", 0))
	parent := parse(os.Args[2])
	if header.PrevBlock != parent.BlockHash() || header.Bits != 0x1e010000 {
		panic("unexpected job")
	}
	cert, err := zkpow.MineV4(header, parent, 0)
	check(err)
	var out bytes.Buffer
	check(header.Serialize(&out))
	fmt.Printf("%x\n", out.Bytes())
	out.Reset()
	out.Write([]byte{4, 0, 0, 0})
	check(cert.Serialize(&out))
	fmt.Printf("%x\n", out.Bytes())
}
