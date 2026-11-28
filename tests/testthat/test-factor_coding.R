# Coding of factors in the data matrices. JAGS needs binary variables as 0/1
# (e.g., dbern()) and other categorical variables as 1, 2, ... (e.g.,
# dcat()). All factor columns of the data matrices are coded this way, also
# complete factors that have no model and only come in as variables of a model
# frame (e.g., auxiliary variables).

test_that("a complete binary factor without a model is coded 0/1", {
  # set-up: B1 (binary) and O1 (three categories) are complete and only
  # auxiliary variables, so they have no model
  fit <- lme_imp(
    y ~ C1 + (1 | id),
    auxvars = ~ B1 + O1,
    data = longDF,
    n.adapt = 0,
    n.iter = 0,
    mess = FALSE
  )

  # one row per subject (B1 and O1 are on the level of id), in the order of
  # the subjects in the data
  M <- fit$data_list$M_id
  subjects <- longDF[match(unique(longDF$id), longDF$id), ]

  # binary: 0/1; three categories: 1, 2, 3
  expect_equal(unname(M[, "B1"]), as.integer(subjects$B1) - 1)
  expect_equal(unname(M[, "O1"]), as.integer(subjects$O1))
})


test_that("a binary factor is coded 0/1 with and without a model", {
  # set-up: B2 is incomplete (it has a model), B1 is complete and auxiliary
  # (no model)
  fit <- lm_imp(
    y ~ C1 + B2,
    auxvars = ~B1,
    data = wideDF,
    n.adapt = 0,
    n.iter = 0,
    mess = FALSE
  )
  M <- fit$data_list$M_lvlone

  expect_setequal(na.omit(M[, "B2"]), c(0, 1))
  expect_setequal(M[, "B1"], c(0, 1))
})
