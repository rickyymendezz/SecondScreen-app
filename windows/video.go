package main

import (
	"bytes"
	"encoding/binary"
)

// Kinds of units in compressed video that matter here.
const (
	h264Keyframe, h264Sequence, h264Picture, h264Delimiter, h264Filler = 5, 7, 8, 9, 12

	hevcFirstKeyframe, hevcLastKeyframe        = 16, 21
	hevcVideo, hevcPicture, hevcDelim, hevcFil = 32, 34, 35, 38
)

// unpack turns what an encoder delivers, units behind start codes, into what
// the iPad wants: the parameter sets on their own, and every other unit behind
// its length.
func unpack(stream []byte, isHEVC bool) (sets [][]byte, picture []byte, isKeyframe bool) {
	for _, unit := range split(stream) {
		var isSet, isPadding bool
		if isHEVC {
			kind := unit[0] >> 1 & 0x3F
			isSet = kind >= hevcVideo && kind <= hevcPicture
			isPadding = kind == hevcDelim || kind == hevcFil
			isKeyframe = isKeyframe || kind >= hevcFirstKeyframe && kind <= hevcLastKeyframe
		} else {
			kind := unit[0] & 0x1F
			isSet = kind == h264Sequence || kind == h264Picture
			isPadding = kind == h264Delimiter || kind == h264Filler
			isKeyframe = isKeyframe || kind == h264Keyframe
		}
		switch {
		case isSet:
			sets = append(sets, unit)
		case !isPadding:
			picture = append(binary.BigEndian.AppendUint32(picture, uint32(len(unit))), unit...)
		}
	}
	return sets, picture, isKeyframe
}

// split finds the units between the start codes 00 00 01.
func split(stream []byte) (units [][]byte) {
	startCode := []byte{0, 0, 1}
	_, rest, found := bytes.Cut(stream, startCode)
	for found {
		var unit []byte
		unit, rest, found = bytes.Cut(rest, startCode)
		// A unit never ends with a zero. Those belong to the next start code.
		if unit = bytes.TrimRight(unit, "\x00"); len(unit) > 0 {
			units = append(units, unit)
		}
	}
	return units
}
