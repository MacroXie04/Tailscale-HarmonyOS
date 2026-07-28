//go:build cgo

package main

type engineRuntimeRole int32

const (
	engineRoleAuthentication engineRuntimeRole = 1
	engineRoleVPN            engineRuntimeRole = 2
)

func validEngineRuntimeRole(role engineRuntimeRole) bool {
	return role == engineRoleAuthentication || role == engineRoleVPN
}

func (role engineRuntimeRole) isAuthentication() bool {
	return role == engineRoleAuthentication
}
