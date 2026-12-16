# Invariants

- [ ] Open swipes array total outstanding principal always equals merchant total principal outstanding
- [ ] Current total swipe percentage equals sum of open swipes array
- [ ] Stored open swipes array contains no swipe without 0 outstanding principal
- [ ] swipes array can never hold a discounted swipe -- a discounted swipe needs to be closed in the same transaction
- [ ] Needs to handle 1 penny swipes and repayments properly