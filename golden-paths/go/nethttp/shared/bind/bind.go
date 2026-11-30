// GENERATED from golden-paths-shared/go/shared/bind/bind.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
// Package bind is C2 for the Go paths that validate with go-playground/validator/v10 (B264): Gin (its bundled
// validator, through `binding` tags), Echo (its Validator) and Fiber (none built in). net/http never imports this
// package, so its binary stays stdlib-only.
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package bind

import (
	"errors"
	"reflect"
	"strings"

	"github.com/go-playground/validator/v10"

	"weyland.lab/golden/shared"
)

// ItemIn is C2's typed body. Name is a pointer so a missing name fails `required` rather than reading as "".
// The same rules appear twice: `binding` is Gin's tag name, `validate` is validator/v10's default.
type ItemIn struct {
	Name *string  `json:"name" binding:"required,min=1,max=64" validate:"required,min=1,max=64"`
	Tags []string `json:"tags" binding:"max=5" validate:"max=5"`
}

// Values are the bound body as the store takes it (tags never nil).
func (in ItemIn) Values() (string, []string) {
	if in.Tags == nil {
		return *in.Name, []string{}
	}
	return *in.Name, in.Tags
}

// JSONNames makes v name a failed field by its JSON name (name, tags), never its Go name.
func JSONNames(v *validator.Validate) *validator.Validate {
	v.RegisterTagNameFunc(func(f reflect.StructField) string { return strings.Split(f.Tag.Get("json"), ",")[0] })
	return v
}

// Validator is a validator/v10 instance with JSON field names (Echo's Validator; Fiber calls Struct directly).
type Validator struct{ V *validator.Validate }

func New() *Validator { return &Validator{V: JSONNames(validator.New())} }

func (v *Validator) Validate(i any) error { return v.V.Struct(i) }

// Error is C2's 422 for a body that failed to bind or validate: each failed field, else the JSON error.
func Error(err error) *shared.APIError {
	var ve validator.ValidationErrors
	if errors.As(err, &ve) {
		fields := make([]shared.FieldError, 0, len(ve))
		for _, fe := range ve {
			fields = append(fields, shared.FieldError{Field: fe.Field(), Message: "fails " + fe.Tag()})
		}
		return shared.Invalid(fields...)
	}
	return shared.JSONError(err)
}
