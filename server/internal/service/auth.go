package service

import (
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/golang-jwt/jwt/v5"
	"github.com/wss-radio/server/internal/model"
	"github.com/wss-radio/server/internal/repo"
	"golang.org/x/crypto/bcrypt"
)

var (
	ErrInvalidCredentials = errors.New("invalid email or password")
	ErrEmailTaken         = errors.New("email already registered")
	ErrValidation         = errors.New("invalid input")
)

type AuthService struct {
	users  *repo.UserRepo
	secret string
	expiry time.Duration
}

func NewAuthService(users *repo.UserRepo, secret string, expiry time.Duration) *AuthService {
	return &AuthService{users: users, secret: secret, expiry: expiry}
}

func (s *AuthService) Register(email, password string) (*model.User, string, error) {
	email = strings.TrimSpace(strings.ToLower(email))
	if !strings.Contains(email, "@") || len(email) > 191 {
		return nil, "", fmt.Errorf("%w: invalid email", ErrValidation)
	}
	if utf8.RuneCountInString(password) < 8 {
		return nil, "", fmt.Errorf("%w: password must be at least 8 characters", ErrValidation)
	}

	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return nil, "", err
	}
	if _, err := s.users.ByEmail(email); err == nil {
		return nil, "", ErrEmailTaken
	} else if !errors.Is(err, repo.ErrNotFound) {
		return nil, "", err
	}

	u := &model.User{Email: email, PasswordHash: string(hash)}
	if err := s.users.Create(u); err != nil {
		return nil, "", err
	}
	tok, err := s.issueToken(u.ID)
	return u, tok, err
}

func (s *AuthService) Login(email, password string) (*model.User, string, error) {
	u, err := s.users.ByEmail(strings.TrimSpace(strings.ToLower(email)))
	if err != nil {
		if errors.Is(err, repo.ErrNotFound) {
			return nil, "", ErrInvalidCredentials
		}
		return nil, "", err
	}
	if bcrypt.CompareHashAndPassword([]byte(u.PasswordHash), []byte(password)) != nil {
		return nil, "", ErrInvalidCredentials
	}
	tok, err := s.issueToken(u.ID)
	return u, tok, err
}

func (s *AuthService) issueToken(userID uint64) (string, error) {
	claims := jwt.MapClaims{
		"sub": float64(userID),
		"iat": time.Now().Unix(),
		"exp": time.Now().Add(s.expiry).Unix(),
	}
	return jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString([]byte(s.secret))
}
